import subprocess
import sys
from datetime import datetime
from pathlib import Path

def run_git(args: list[str], cwd: Path, check: bool = True) -> subprocess.CompletedProcess:
    """Run a git command and return the result."""
    result = subprocess.run(
        ["git", *args],
        cwd=cwd,
        text=True,
        capture_output=True
    )
    if check and result.returncode != 0:
        print(f"\n[ERROR] Command failed: git {' '.join(args)}")
        if result.stderr:
            print(result.stderr.strip())
        sys.exit(result.returncode)
    return result

def main():
    # Automatically target the folder where this script is located
    repo_dir = Path(__file__).resolve().parent

    # 1. Verify this is a valid Git repository
    if not (repo_dir / ".git").exists():
        print(f"[ERROR] No .git folder found in: {repo_dir}")
        print("Make sure you place this script inside your Git repository folder.")
        sys.exit(1)

    # 2. Check current branch name (handles brand-new repos with no commits yet)
    branch_res = run_git(["rev-parse", "--abbrev-ref", "HEAD"], cwd=repo_dir, check=False)
    if branch_res.returncode == 0 and branch_res.stdout.strip() not in ("", "HEAD"):
        branch = branch_res.stdout.strip()
    else:
        sym_res = run_git(["symbolic-ref", "--short", "HEAD"], cwd=repo_dir, check=False)
        branch = sym_res.stdout.strip() if sym_res.returncode == 0 and sym_res.stdout.strip() else "main"

    print(f"Scanning folder: {repo_dir}")

    # 3. Stage ALL changes (additions, modifications, renames, and deletions)
    run_git(["add", "-A"], cwd=repo_dir)

    # 4. Check if there are actually any changes to sync
    status_res = run_git(["status", "--porcelain"], cwd=repo_dir)
    changes = status_res.stdout.strip()

    if changes:
        print("\nChanges detected:")
        print(changes)
        timestamp = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
        commit_msg = f"Sync files ({timestamp})"
        run_git(["commit", "-m", commit_msg], cwd=repo_dir)
        print(f"\nCommitted: {commit_msg}")
    else:
        print("\nNo local file changes detected. Verifying remote state...")

    # 5. Force push to guarantee the GitHub repo matches local 100%
    print(f"Syncing to GitHub ({branch})...")
    run_git(["push", "--force", "-u", "origin", branch], cwd=repo_dir)

    print("\n[SUCCESS] GitHub repository now matches your local folder 100%.")

if __name__ == "__main__":
    main()
