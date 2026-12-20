// SPDX-License-Identifier: GPL-3.0-only
// Adapted for Moonshift from kryksyh/audacity-meta-deformer-ext, revision
// e171734ab804e8dc5aea4dfcd895970ccb498778 (mlxnetwork.cpp/.h, model.cpp).
// Use Meta's existing checkpoint loader and FP32 STFT/ISTFT. Only the
// real-valued network runs in MLX. One instance lives for the whole take.
#include <array>
#include <cstdio>
#include <unordered_map>
#include <torch/custom_class.h>
#include <mlx/array.h>
#include <algorithm>
#include <cmath>
#include <stdexcept>

#include <ATen/ATen.h>
#include <mlx/device.h>
#include <mlx/fast.h>
#include <mlx/memory.h>
#include <mlx/ops.h>
#include <mlx/transforms.h>

namespace deformer {
namespace mx = mlx::core;
using mx::array;
using std::string;
using std::to_string;


using Weights = c10::Dict<string, at::Tensor>;

struct MlxNetwork final : torch::CustomClassHolder {
    explicit MlxNetwork(Weights weights, int64_t levels, int64_t blocks);
    at::Tensor separate(at::Tensor spectrum);
    using Array = mx::array;

    static constexpr int slots = 12;
    static constexpr double bandRatios[] = { 0.175, 0.392, 0.433 };
    static constexpr int strides[] = { 1, 4, 16 };
    static constexpr int depths[] = { 3, 2, 1 };
    static std::array<int, 3> bandSizes(int bins);
    static int padding(int band, int size);
    const int64_t m_levels, m_blocks;
private:
    struct Level {
        Array skip;
        std::array<int, 3> bins;
        std::array<int, 3> reduced;
    };

    const Array& param(const std::string& key) const;
    Array linear(const std::string& layer, const Array& x) const;
    Array mixBand(const std::string& layer, Array rows, int depth) const;
    Array attention(const std::string& layer, const Array& rows, int tokensPerStream, bool mlp) const;
    Array encode(Array x, std::vector<Level>& levels) const;
    Array decode(Array x, const std::vector<Level>& levels, int stem) const;

    std::unordered_map<string, Array> m_weights;
};

std::array<int, 3> MlxNetwork::bandSizes(int bins)
{
    const int low = std::ceil(bins * bandRatios[0]);
    const int mid = std::ceil(bins * (bandRatios[0] + bandRatios[1]));
    return { low, mid - low, bins - mid };
}

int MlxNetwork::padding(int band, int size)
{
    const int stride = strides[band];
    return band == 0 ? 2 : (stride - size % stride) % stride;
}

namespace {
array toHalf(const at::Tensor& tensor)
{
    auto data = tensor.contiguous();
    mx::Shape shape(data.sizes().begin(), data.sizes().end());
    return mx::astype(array(data.data_ptr<float>(), shape), mx::float16);
}

array gelu(const array& x)
{
    return x * (array(1.f, x.dtype()) + mx::erf(x / array(std::sqrt(2.f), x.dtype()))) / array(2.f, x.dtype());
}

array rowRange(const array& x, int start, int count)
{
    return mx::slice(x, { start, 0, 0 }, { start + count, x.shape(1), x.shape(2) });
}
}

bool available()
{
    return mx::is_available(mx::Device::gpu);
}

MlxNetwork::MlxNetwork(Weights weights, int64_t levels, int64_t blocks)
    : m_levels(levels), m_blocks(blocks)
{
    TORCH_CHECK(levels >= 2 && levels <= 3 && blocks >= 1 && blocks <= 12,
                "Unsupported DeFormer architecture.");
    TORCH_CHECK(available(), "DeFormer MLX requires a Metal GPU.");
    mx::set_default_device(mx::Device::gpu);
    mx::set_cache_limit(512ULL << 20);
    std::vector<array> pending;
    for (const auto& item : weights) {
        const auto& name = item.key();
        auto value = toHalf(item.value().to(at::kFloat));
        if (name.ends_with(".weight")) {
            if (value.ndim() == 4) {
                value = name.starts_with("upsamplers.") ? mx::transpose(value, { 1, 2, 3, 0 })
                                                        : mx::transpose(value, { 0, 2, 3, 1 });
            } else if (value.ndim() == 3) {
                value = mx::transpose(value, { 0, 2, 1 });
            }
        }
        m_weights.emplace(name, value);
        pending.push_back(value);
    }
    mx::eval(std::move(pending));
}

const array& MlxNetwork::param(const string& key) const
{
    const auto it = m_weights.find(key);
    if (it == m_weights.end()) {
        throw std::runtime_error("Missing DeFormer parameter: " + key);
    }
    return it->second;
}

array MlxNetwork::linear(const string& layer, const array& x) const
{
    return mx::addmm(param(layer + ".bias"), x, mx::transpose(param(layer + ".weight")));
}

array MlxNetwork::mixBand(const string& layer, array rows, int depth) const
{
    for (int i = 0; i < depth; ++i) {
        const auto prefix = layer + ".layers." + to_string(i) + ".";
        const auto norm = [&](const string& id, const array& x) {
            auto flat = mx::reshape(x, { x.shape(0), -1 });
            auto y = mx::fast::layer_norm(flat, std::nullopt, std::nullopt, 1e-5f);
            return mx::reshape(y, x.shape()) * param(prefix + id + ".weight") + param(prefix + id + ".bias");
        };
        const auto conv = [&](const string& id, const array& x, int groups = 1) {
            const auto& w = param(prefix + id + ".weight");
            return mx::conv1d(x, w, 1, w.shape(1) / 2, 1, groups) + param(prefix + id + ".bias");
        };
        auto gate = mx::split(conv("expand", norm("norm_in", rows)), 2, -1);
        auto filtered = conv("depthwise", gate[0] * mx::sigmoid(gate[1]), gate[0].shape(-1));
        auto hidden = norm("norm_hidden", filtered);
        rows = rows + conv("project", hidden * mx::sigmoid(hidden));
    }
    return gelu(rows);
}

array MlxNetwork::attention(const string& layer, const array& rows, int tokensPerStream, bool mlp) const
{
    const string prefix = layer + ".attn.";
    const string ff = layer.substr(0, layer.rfind('.')) + ".mlp.";
    const int width = rows.shape(2);
    const int length = rows.shape(1);
    const int head = param(prefix + "q_norm.scale").size();
    if (head <= 0 || head % 4 || width % head) {
        throw std::runtime_error("Invalid DeFormer attention dimensions.");
    }

    const auto norm = [&](const string& key, const array& x) {
        return mx::fast::layer_norm(x, param(key + ".weight"), param(key + ".bias"), 1e-5f);
    };
    const auto rotate = [&](const array& x, const string& scale) {
        // The second half of each head restarts at each stream boundary.
        auto halves = mx::split(mx::fast::rms_norm(x, param(prefix + scale), 1e-6f), 2, -1);
        auto local = mx::reshape(halves[1], { -1, tokensPerStream, head / 2 });
        auto absolute = mx::fast::rope(halves[0], head / 2, true, 10000.f, 1.f, 0);
        local = mx::fast::rope(local, head / 2, true, 10000.f, 1.f, 0);
        return mx::concatenate({ absolute, mx::reshape(local, halves[1].shape()) }, -1);
    };

    const int batch = std::max(1, 16384 / length);
    std::vector<array> parts;
    for (int start = 0; start < rows.shape(0); start += batch) {
        auto part = rowRange(rows, start, std::min(batch, rows.shape(0) - start));
        auto qkv = linear(prefix + "qkv", norm(layer + ".norm", part));
        qkv = mx::reshape(qkv, { part.shape(0), length, 3, width / head, head });
        auto values = mx::unstack(mx::transpose(qkv, { 2, 0, 3, 1, 4 }), 0);
        auto q = rotate(values[0], "q_norm.scale");
        auto k = rotate(values[1], "k_norm.scale");
        auto out = mx::fast::scaled_dot_product_attention(q, k, values[2], 1.f / std::sqrt(float(head)));
        part = part + linear(prefix + "out", mx::reshape(mx::swapaxes(out, 1, 2), part.shape()));
        if (mlp) {
            auto hidden = linear(ff + "mlp.0", norm(ff + "norm", part));
            part = part + linear(ff + "mlp.2", gelu(hidden));
        }
        mx::async_eval(part);
        parts.push_back(part);
    }
    auto result = mx::concatenate(parts, 0);
    mx::eval(result);
    // Release unused Metal buffers without changing the process-wide cache limit.
    if (mx::get_cache_memory() > (1ULL << 30)) {
        mx::clear_cache();
    }
    return result;
}

array MlxNetwork::encode(array x, std::vector<Level>& levels) const
{
    for (int i = 0; i < m_levels; ++i) {
        const auto encoder = "encoder." + to_string(i) + ".";
        auto bins = bandSizes(x.shape(0));
        std::array<int, 3> reduced;
        std::vector<array> bands;
        int start = 0;
        for (int j = 0; j < 3; ++j) {
            const auto conv = encoder + "band_convs." + to_string(j);
            const int pad = padding(j, bins[j]);
            auto band = mx::pad(rowRange(x, start, bins[j]), { 0 }, { pad / 2 }, { pad - pad / 2 });
            auto filtered = mx::conv2d(mx::expand_dims(band, 0), param(conv + ".weight"), { strides[j], 1 });
            auto rows = mx::squeeze(filtered, 0) + param(conv + ".bias");
            reduced[j] = rows.shape(0);
            bands.push_back(mixBand(encoder + "band_mixers." + to_string(j), rows, depths[j]));
            start += bins[j];
        }
        auto skip = mx::concatenate(bands, 0);
        levels.push_back({ skip, bins, reduced });
        auto merged = mx::conv2d(mx::expand_dims(skip, 0), param(encoder + "merge.weight"), { 1, 1 }, { 1, 1 });
        x = mx::squeeze(merged, 0) + param(encoder + "merge.bias");
        mx::eval(skip, x);
    }
    return x;
}

array MlxNetwork::decode(array x, const std::vector<Level>& levels, int stem) const
{
    x = linear("bottleneck.contract", x) * mx::take(param("bottleneck.affine_scale"), stem, 0)
        + mx::take(param("bottleneck.affine_shift"), stem, 0);
    for (int i = 0; i < m_levels; ++i) {
        const auto& level = levels[m_levels - i - 1];
        const auto fusion = "fusions." + to_string(i);
        const int bins = x.shape(0);
        const int times = x.shape(1);
        const int channels = x.shape(2);
        auto joined = attention(fusion + ".attn", mx::concatenate({ x, level.skip }, 1), times, true);
        auto paired = mx::swapaxes(mx::reshape(joined, { bins, 2, times, channels }), 1, 2);
        x = linear(fusion + ".proj", mx::reshape(paired, { bins, times, 2 * channels }));

        auto layer = "upsamplers." + to_string(i);
        if (i == m_levels - 1) {
            layer += ".slots." + to_string(stem);
        }
        std::vector<array> bands;
        int start = 0;
        for (int j = 0; j < 3; ++j) {
            auto conv = layer + ".band_convs." + to_string(j);
            auto band = mx::expand_dims(rowRange(x, start, level.reduced[j]), 0);
            auto up = mx::conv_transpose2d(band, param(conv + ".weight"), { strides[j], 1 });
            auto rows = mx::squeeze(up, 0) + param(conv + ".bias");
            bands.push_back(rowRange(rows, (rows.shape(0) - level.bins[j]) / 2, level.bins[j]));
            start += level.reduced[j];
        }
        x = mx::concatenate(bands, 0);
    }
    return x;
}

at::Tensor MlxNetwork::separate(at::Tensor spectrum)
{
    // The upstream CLI passes one [1, 4, frequency, time] window on CPU.
    TORCH_CHECK(spectrum.dim() == 4 && spectrum.size(0) == 1 && spectrum.size(1) == 4 &&
                spectrum.device().is_cpu() && spectrum.scalar_type() == at::kFloat,
                "Expected one FP32 stereo spectrogram.");
    const int times = spectrum.size(3);
    auto input = spectrum.squeeze(0).permute({ 1, 2, 0 });
    std::vector<Level> levels;
    auto x = encode(toHalf(input), levels);
    const int freq = x.shape(0);
    const int width = param("bottleneck.embed").shape(-1);
    x = mx::reshape(linear("bottleneck.expand", x), { freq, times, slots, width });
    x = mx::transpose(x, { 2, 0, 1, 3 }) + param("bottleneck.embed");
    mx::eval(x);

    for (int i = 0; i < m_blocks; ++i) {
        const auto block = "bottleneck.blocks." + to_string(i);
        auto rows = mx::reshape(mx::swapaxes(x, 0, 1), { freq, slots * times, width });
        rows = attention(block + ".time_attn", rows, times, false);
        x = mx::transpose(mx::reshape(rows, { freq, slots, times, width }), { 2, 1, 0, 3 });
        rows = attention(block + ".freq_attn", mx::reshape(x, { times, slots * freq, width }), freq, true);
        std::printf("DEFORMER_BLOCK %d %d\n", i + 1, int(m_blocks));
        std::fflush(stdout);
        x = mx::transpose(mx::reshape(rows, { times, slots, freq, width }), { 1, 2, 0, 3 });
    }

    std::vector<at::Tensor> output;
    for (int stem = 0; stem < slots; ++stem) {
        auto decoded = decode(mx::take(x, stem, 0), levels, stem);
        if (decoded.shape() != mx::Shape{ static_cast<int>(spectrum.size(2)), times, 4 }) {
            throw std::runtime_error("Invalid DeFormer output dimensions.");
        }
        auto data = mx::contiguous(mx::astype(decoded, mx::float32));
        mx::eval(data);
        // Copy before the MLX buffer goes out of scope.
        auto packed = at::from_blob(data.data<float>(), { spectrum.size(2), times, 4 }, at::kFloat);
        output.push_back(packed.permute({ 2, 0, 1 }).contiguous());
        std::printf("DEFORMER_SLOT %d %d\n", stem + 1, slots);
        std::fflush(stdout);
    }
    return at::stack(output);
}

TORCH_LIBRARY(moonshift, module)
{
    module.def("has_mlx() -> bool", &available);
    module.class_<MlxNetwork>("DeFormer")
        .def(torch::init<Weights, int64_t, int64_t>())
        .def("separate", &MlxNetwork::separate);
}
}
