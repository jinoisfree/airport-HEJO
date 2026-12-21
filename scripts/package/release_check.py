"""소스 검사와 읽기 전용 릴리스 대조의 공통 진입점."""
from pathlib import Path
import sys


def main(args):
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    try:
        if args[:1] == ["check"]:
            from release_local import main as run
        elif args and args[0] in ("status", "github", "verify", "floor"):
            from release_remote import main as run
        else:
            print("사용법: release_check.py {check,status,github,verify,floor} --source DIR", file=sys.stderr)
            return 2
        return run(args)
    except (ImportError, OSError, ValueError) as error:
        print(f"릴리스 검사 실패 ({type(error).__name__})", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
