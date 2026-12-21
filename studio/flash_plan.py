"""Write a Flash arrangement and ABC score without loading the audio renderer."""
import argparse
from pathlib import Path

from acemusic.backend import add_model_arguments, worker_commands
from acemusic.options import validate_options
from acemusic.pipeline import Pipeline
from acemusic.session import Session


def main():
    parser = argparse.ArgumentParser()
    add_model_arguments(parser)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--caption", required=True)
    parser.add_argument("--lyrics", default="")
    parser.add_argument("--seed", type=int)
    parser.add_argument("--duration", type=float)
    args = parser.parse_args()
    options = validate_options(dict(caption=args.caption, lyrics=args.lyrics,
                                    seed=args.seed, duration=args.duration, abc=True, music=False))
    session = Session(args.out, options)
    pipeline = Pipeline(worker_commands(args), session.directory / "logs", staged=True, quiet=False)
    try:
        pipeline.run(session)
    finally:
        pipeline.close()
    if session.status != "complete":
        raise RuntimeError("ACE could not finish the melody.")


if __name__ == "__main__":
    main()
