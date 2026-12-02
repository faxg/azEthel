import os
import re
import shutil
import subprocess
from dataclasses import dataclass
from pathlib import Path
from tempfile import TemporaryDirectory

SHA = re.compile(r"[0-9a-fA-F]{40}")


class CheckError(Exception):
    pass


@dataclass(frozen=True)
class Source:
    name: str
    url: str
    default_ref: str
    default_commit: str
    required_files: tuple[str, ...]
    required_markers: tuple[tuple[str, tuple[str, ...]], ...] = ()


SOURCES = (
    Source(
        "ethelapp", "https://gitlab.com/ethz-ai-for-education/ethel/ethelapp.git",
        "refs/tags/deploy-ethelapp-prod-20261122T204717Z",
        "f9dd2ba7ba34bd91d0bdb48816a70a4c5b770aed",
        ("backend/Dockerfile", "backend/alembic.ini", "scripts/make_ethelapp_admin.py",
         "package.json", "package-lock.json"),
        (("backend/Dockerfile", ("FROM node:", "COPY backend", "VCS_REF", "EXPOSE 8000")),),
    ),
    Source(
        "ethelflow", "https://gitlab.com/ethz-ai-for-education/ethel/ethelflow.git",
        "refs/tags/deploy-ethelflow-prod-20261122T204637Z",
        "ba14c73b38d3a4a7ced312b2894631cf7e8fd555",
        ("ethelflow.Dockerfile", "alembic.ini", "scripts/create_api_key.py", "DEPLOYMENT.md",
         "requirements_lock.txt", "ethelflow/assets/requirements-azure-blob.txt"),
        (
            ("ethelflow.Dockerfile", ("AS runtime", "SOURCE_REVISION",
                                      "ETHELFLOW_INSTALL_AZURE_BLOB")),
            ("DEPLOYMENT.md", (
                "ETHELFLOW_RUNTIME_MODE=deployed", "python -m ethelflow",
                "ethelflow.agents.embedding", "ethelflow.agents.search_vectors",
                "ethelflow.agents.retrieve_chunks", "ethelflow.agents.complete_template",
                "ethelflow.agents.reasoning", "ethelflow.agents.file_to_text",
                "ethelflow.agents.provider_files", "ethelflow.derivation_worker",
                "ethelflow.agents.store_text", "ethelflow.agents.chunk_text",
                "ethelflow.agents.store_chunks", "ethelflow.agents.store_vectors",
                "--check-ready", "create_api_key.py",
            )),
        ),
    ),
)


def run(args: list[str], *, cwd: Path | None = None, timeout: int = 60) -> str:
    executable = shutil.which(args[0])
    if executable is None:
        raise CheckError(f"Install {args[0]} and rerun.")
    try:
        completed = subprocess.run(
            [executable, *args[1:]], cwd=cwd, timeout=timeout, check=True,
            stdin=subprocess.DEVNULL, capture_output=True, text=True, errors="replace",
            env={**os.environ, "GIT_TERMINAL_PROMPT": "0", "AZURE_EXTENSION_USE_DYNAMIC_INSTALL": "no"},
        )
    except subprocess.TimeoutExpired as error:
        raise CheckError(f"{args[0]} did not respond within {timeout}s.") from error
    except subprocess.CalledProcessError as error:
        raise CheckError(f"{args[0]} exited with code {error.returncode}.") from error
    except OSError as error:
        raise CheckError(f"Could not run {args[0]}: {error.strerror or type(error).__name__}.") from error
    return completed.stdout.strip()


def select_ref(source: Source, ref: str) -> str:
    if SHA.fullmatch(ref):
        return ref.lower()
    if not ref or ref.startswith("-") or (
        ref.startswith("refs/") and not ref.startswith(("refs/heads/", "refs/tags/"))
    ):
        raise CheckError("Use a branch, tag or full commit SHA.")
    candidates = (ref,) if ref.startswith("refs/") else (f"refs/heads/{ref}", f"refs/tags/{ref}")
    for candidate in candidates:
        try:
            run(["git", "check-ref-format", candidate])
        except CheckError as error:
            raise CheckError(f"Could not validate ref {ref!r}: {error}") from error
    try:
        advertised = run(["git", "ls-remote", "--refs", "--", source.url, *candidates])
    except CheckError as error:
        raise CheckError(f"Could not list refs; check GitLab connectivity and access. {error}") from error
    names = {line.split("\t", 1)[-1] for line in advertised.splitlines()}
    matches = names.intersection(candidates)
    if not matches:
        raise CheckError(f"Ref {ref!r} was not found.")
    if len(matches) > 1:
        raise CheckError(f"Ref {ref!r} is ambiguous; use refs/heads/ or refs/tags/.")
    return matches.pop()


def resolve(source: Source, requested: str | None) -> str:
    if not shutil.which("git"):
        raise CheckError("Install Git and rerun.")
    ref = select_ref(source, source.default_ref if requested is None else requested)
    with TemporaryDirectory(prefix="azethel-") as directory:
        path = Path(directory)
        run(["git", "init", "--quiet"], cwd=path)
        try:
            run(["git", "fetch", "--quiet", "--depth=1", "--no-tags", "--", source.url, ref], cwd=path)
            commit = run(["git", "rev-parse", "--verify", "FETCH_HEAD^{commit}"], cwd=path)
        except CheckError as error:
            raise CheckError(f"Could not fetch {ref!r} as a commit; check the ref and repository access. {error}") from error
        expected = source.default_commit if requested is None else ref if SHA.fullmatch(ref) else None
        if expected is not None and commit != expected:
            raise CheckError(f"Resolved {ref!r} to {commit}, not expected {expected}.")
        for filename in source.required_files:
            kind = run(["git", "ls-tree", "--format=%(objecttype)", commit, "--", filename], cwd=path)
            if kind != "blob":
                raise CheckError(f"Commit {commit} lacks required file {filename}.")
        for filename, markers in source.required_markers:
            content = run(["git", "show", f"{commit}:{filename}"], cwd=path)
            for marker in markers:
                if marker not in content:
                    raise CheckError(f"Commit {commit} lacks build contract {marker!r} in {filename}.")
        return commit
