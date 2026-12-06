#!/usr/bin/env python3
"""Search Hugging Face for RVC voice models and download/validate them locally.

Examples:
  python fetch_voice.py --search "Vocalist Name"
  python fetch_voice.py my_voice owner/repo-name
  python fetch_voice.py my_voice https://example.com/voice.zip
"""

import argparse
import datetime
import json
import os
import re
import shutil
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
STACK_DIR = HERE.parent
VOICES_DIR = STACK_DIR / "models" / "voices"
USER_AGENT = "parody-stack/1.0"
CHUNK_SIZE = 1024 * 1024  # 1 MiB

sys.path.insert(0, str(HERE))


def http_get_json(url: str) -> object:
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=20) as resp:
        return json.loads(resp.read().decode("utf-8"))


def format_mb(size_bytes: int | None) -> str:
    if not size_bytes:
        return "? MB"
    return f"{size_bytes / (1024 * 1024):.1f} MB"


def is_training_checkpoint(name: str) -> bool:
    base = Path(name).name
    return bool(re.match(r"^(G|D)_\d+\.pth$", base, re.IGNORECASE))


def search_hf(query: str, limit: int) -> int:
    variants = [query.strip()]
    compact = re.sub(r"\s+", "", query.strip())
    if compact and compact.lower() != variants[0].lower():
        variants.append(compact)

    repos: dict[str, dict] = {}
    for variant in variants:
        url = (
            "https://huggingface.co/api/models"
            f"?search={urllib.parse.quote(variant)}&limit=25&full=true"
        )
        try:
            items = http_get_json(url)
        except Exception as exc:
            print(f"[fetch] warning: search query {variant!r} failed: {exc}", file=sys.stderr)
            continue
        for item in items:
            rid = item.get("id")
            if rid and not item.get("gated", False):
                repos[rid] = item

    results = []
    for rid, meta in sorted(
        repos.items(),
        key=lambda kv: kv[1].get("lastModified") or "",
        reverse=True,
    ):
        try:
            tree = http_get_json(
                f"https://huggingface.co/api/models/{urllib.parse.quote(rid, safe='/')}/tree/main"
            )
        except Exception:
            continue
        candidates = [
            entry
            for entry in tree
            if entry.get("type") == "file"
            and entry.get("path", "").lower().endswith((".pth", ".index", ".zip"))
        ]
        if not candidates:
            continue
        last_mod = (meta.get("lastModified") or "")[:10] or "unknown"
        results.append((rid, last_mod, candidates))
        if len(results) >= limit:
            break

    if not results:
        print(f"No RVC (.pth/.index/.zip) repos found on Hugging Face for {query!r}.")
        return 0

    print(f"Found {len(results)} Hugging Face RVC repo(s) for {query!r}:\n")
    print(f"{'REPO ID':<42} {'UPDATED':<12} FILES")
    print(f"{'-' * 42} {'-' * 12} {'-' * 40}")
    for rid, last_mod, candidates in results:
        file_desc = ", ".join(
            f"{c['path']} ({format_mb(c.get('size'))})" for c in candidates[:4]
        )
        if len(candidates) > 4:
            file_desc += f", +{len(candidates) - 4} more"
        print(f"{rid:<42} {last_mod:<12} {file_desc}")

    print(
        "\nNote: Hugging Face does not track download counts for raw .zip/.pth RVC repos."
    )
    print("Install one with: ./0_fetch_voice.sh <voice_name> <repo_id>")
    return 0


def download_file(url: str, dest: Path) -> None:
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=60) as resp:
        total = resp.headers.get("Content-Length")
        total_bytes = int(total) if total and total.isdigit() else None
        downloaded = 0
        last_pct = -1
        with open(dest, "wb") as out:
            while True:
                chunk = resp.read(CHUNK_SIZE)
                if not chunk:
                    break
                out.write(chunk)
                downloaded += len(chunk)
                if total_bytes:
                    pct = int(downloaded * 100 / total_bytes)
                    if pct >= last_pct + 10 or downloaded == total_bytes:
                        print(
                            f"\r[fetch] downloading {dest.name}: "
                            f"{format_mb(downloaded)} / {format_mb(total_bytes)} ({pct}%)",
                            end="",
                            flush=True,
                        )
                        last_pct = pct
                else:
                    print(
                        f"\r[fetch] downloading {dest.name}: {format_mb(downloaded)}",
                        end="",
                        flush=True,
                    )
        print()


def choose_hf_files(repo_id: str, wanted_file: str | None) -> tuple[list[dict], str]:
    tree_url = f"https://huggingface.co/api/models/{urllib.parse.quote(repo_id, safe='/')}/tree/main"
    try:
        tree = http_get_json(tree_url)
    except urllib.error.HTTPError as exc:
        raise SystemExit(f"Failed to list Hugging Face repo {repo_id!r}: HTTP {exc.code}")
    except Exception as exc:
        raise SystemExit(f"Failed to list Hugging Face repo {repo_id!r}: {exc}")

    files = [entry for entry in tree if entry.get("type") == "file"]
    if wanted_file:
        matches = [
            f
            for f in files
            if f["path"] == wanted_file or Path(f["path"]).name == wanted_file
        ]
        if not matches:
            available = ", ".join(f["path"] for f in files)
            raise SystemExit(
                f"File {wanted_file!r} not found in {repo_id!r}. Available: {available}"
            )
        chosen = matches[0]
        kind = "zip" if chosen["path"].lower().endswith(".zip") else "direct"
        return [chosen], kind

    pths = [f for f in files if f["path"].lower().endswith(".pth")]
    non_ckpt_pths = [f for f in pths if not is_training_checkpoint(f["path"])]
    if non_ckpt_pths:
        pths = non_ckpt_pths
    indexes = [f for f in files if f["path"].lower().endswith(".index")]
    if pths:
        selected = [pths[0]]
        if indexes:
            added = [f for f in indexes if Path(f["path"]).name.lower().startswith("added_")]
            selected.append(added[0] if added else indexes[0])
        return selected, "direct"

    zips = [f for f in files if f["path"].lower().endswith(".zip")]
    if not zips:
        raise SystemExit(f"No .pth or .zip files found in {repo_id!r}.")
    under_500m = [z for z in zips if (z.get("size") or 0) <= 500 * 1024 * 1024]
    pool = under_500m if under_500m else zips
    pool.sort(key=lambda z: z.get("size") or 0)
    return [pool[0]], "zip"


def safe_extract_zip(zip_path: Path, extract_dir: Path) -> tuple[Path, Path | None, str, str | None]:
    extracted_pths: list[Path] = []
    extracted_indexes: list[Path] = []
    orig_map: dict[Path, str] = {}

    with zipfile.ZipFile(zip_path) as zf:
        for info in zf.infolist():
            if info.is_dir():
                continue
            member_path = Path(info.filename)
            parts = member_path.parts
            if (
                member_path.is_absolute()
                or ".." in parts
                or any(p == "__MACOSX" for p in parts)
                or member_path.name.startswith("._")
            ):
                continue
            lower = member_path.name.lower()
            if not lower.endswith((".pth", ".index")):
                continue
            target = (extract_dir / member_path).resolve()
            if extract_dir.resolve() not in target.parents:
                raise SystemExit(f"Unsafe path in zip archive: {info.filename!r}")
            target.parent.mkdir(parents=True, exist_ok=True)
            with zf.open(info) as src, open(target, "wb") as dst:
                shutil.copyfileobj(src, dst)
            orig_map[target] = info.filename
            if lower.endswith(".pth"):
                extracted_pths.append(target)
            else:
                extracted_indexes.append(target)

    if not extracted_pths:
        raise SystemExit(f"No .pth model found inside {zip_path.name}")

    non_ckpt = [p for p in extracted_pths if not is_training_checkpoint(p.name)]
    pth_pool = non_ckpt if non_ckpt else extracted_pths
    pth_pool.sort(key=lambda p: (len(p.parts), p.name.lower()))
    chosen_pth = pth_pool[0]

    chosen_index = None
    orig_index_name = None
    if extracted_indexes:
        added = [p for p in extracted_indexes if p.name.lower().startswith("added_")]
        trained = [p for p in extracted_indexes if p.name.lower().startswith("trained_")]
        idx_pool = added or [p for p in extracted_indexes if p not in trained] or extracted_indexes
        idx_pool.sort(key=lambda p: (len(p.parts), p.name.lower()))
        chosen_index = idx_pool[0]
        orig_index_name = orig_map[chosen_index]

    return chosen_pth, chosen_index, orig_map[chosen_pth], orig_index_name


def validate_model(pth_path: Path, index_path: Path | None) -> tuple[str, int, int, int | None]:
    import faiss
    from rvc_infer import load_voice

    _, tgt_sr, if_f0, version = load_voice(str(pth_path))
    ntotal = None
    if index_path is not None:
        idx = faiss.read_index(str(index_path))
        ntotal = int(idx.ntotal)
    return version, if_f0, tgt_sr, ntotal


def fetch_voice(voice_name: str, source: str, wanted_file: str | None, force: bool) -> int:
    if not re.fullmatch(r"[A-Za-z0-9._-]+", voice_name):
        raise SystemExit(
            f"Invalid voice name {voice_name!r}. Use only letters, numbers, '.', '_', or '-'."
        )

    VOICES_DIR.mkdir(parents=True, exist_ok=True)
    target_dir = VOICES_DIR / voice_name
    if target_dir.exists() and any(target_dir.iterdir()):
        if not force:
            raise SystemExit(
                f"Voice folder {target_dir} already exists and is non-empty (use --force to overwrite)."
            )

    with tempfile.TemporaryDirectory(prefix=".fetch_", dir=VOICES_DIR) as tmp_str:
        tmp_dir = Path(tmp_str)
        downloaded_files: list[tuple[Path, str]] = []

        if source.startswith(("http://", "https://")):
            url_name = Path(urllib.parse.urlparse(source).path).name or "download.bin"
            dest = tmp_dir / url_name
            download_file(source, dest)
            downloaded_files.append((dest, url_name))
            source_label = source
        else:
            repo_id = source.strip("/")
            chosen, _ = choose_hf_files(repo_id, wanted_file)
            for entry in chosen:
                rpath = entry["path"]
                url = (
                    f"https://huggingface.co/{urllib.parse.quote(repo_id, safe='/')}"
                    f"/resolve/main/{urllib.parse.quote(rpath, safe='/')}"
                )
                dest = tmp_dir / Path(rpath).name
                download_file(url, dest)
                downloaded_files.append((dest, rpath))
            source_label = f"https://huggingface.co/{repo_id}"

        staged_pth = tmp_dir / f"{voice_name}.pth"
        staged_index: Path | None = None
        orig_pth_name: str
        orig_index_name: str | None = None

        zips = [(p, orig) for p, orig in downloaded_files if p.suffix.lower() == ".zip" or zipfile.is_zipfile(p)]
        if zips:
            zip_path, zip_orig = zips[0]
            extract_dir = tmp_dir / "extracted"
            extract_dir.mkdir()
            raw_pth, raw_idx, pth_member, idx_member = safe_extract_zip(zip_path, extract_dir)
            shutil.copy2(raw_pth, staged_pth)
            orig_pth_name = f"{zip_orig} -> {pth_member}"
            if raw_idx is not None:
                staged_index = tmp_dir / f"{voice_name}.index"
                shutil.copy2(raw_idx, staged_index)
                orig_index_name = f"{zip_orig} -> {idx_member}"
        else:
            pths = [(p, orig) for p, orig in downloaded_files if p.suffix.lower() == ".pth"]
            if not pths:
                raise SystemExit("Downloaded file is neither a .zip archive nor a .pth model.")
            shutil.copy2(pths[0][0], staged_pth)
            orig_pth_name = pths[0][1]
            idxs = [(p, orig) for p, orig in downloaded_files if p.suffix.lower() == ".index"]
            if idxs:
                staged_index = tmp_dir / f"{voice_name}.index"
                shutil.copy2(idxs[0][0], staged_index)
                orig_index_name = idxs[0][1]

        print("[fetch] validating RVC model...", flush=True)
        version, if_f0, tgt_sr, ntotal = validate_model(staged_pth, staged_index)
        idx_msg = f", index={ntotal} vectors" if ntotal is not None else ", index=none"
        print(f"[fetch] validated: version={version}, f0={if_f0}, sr={tgt_sr}{idx_msg}", flush=True)

        if target_dir.exists() and force:
            shutil.rmtree(target_dir)
        target_dir.mkdir(parents=True, exist_ok=True)

        final_pth = target_dir / staged_pth.name
        shutil.move(str(staged_pth), str(final_pth))
        if staged_index is not None:
            final_index = target_dir / staged_index.name
            shutil.move(str(staged_index), str(final_index))

        ts = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        lines = [
            f"source: {source_label}",
            f"pth_origin: {orig_pth_name}",
            f"index_origin: {orig_index_name or 'none'}",
            f"metadata: version={version} f0={if_f0} sr={tgt_sr}"
            + (f" index_vectors={ntotal}" if ntotal is not None else ""),
            f"downloaded_utc: {ts}",
        ]
        (target_dir / "source.txt").write_text("\n".join(lines) + "\n", encoding="utf-8")

    print(f"[fetch] installed voice '{voice_name}' in {target_dir}")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    ap.add_argument("--search", metavar="QUERY", help="search Hugging Face for RVC voice models")
    ap.add_argument("--limit", type=int, default=10, help="max repos to display for --search (default 10)")
    ap.add_argument("--file", dest="wanted_file", help="specific filename inside a Hugging Face repo")
    ap.add_argument("--force", action="store_true", help="overwrite an existing voice folder")
    ap.add_argument("voice_name", nargs="?", help="local folder/model name under models/voices/")
    ap.add_argument("source", nargs="?", help="Hugging Face repo (owner/repo) or direct URL")
    args = ap.parse_args()

    if args.search:
        return search_hf(args.search, args.limit)
    if not args.voice_name or not args.source:
        ap.error("provide either --search <query> or <voice_name> <repo_or_url>")
    return fetch_voice(args.voice_name, args.source, args.wanted_file, args.force)


if __name__ == "__main__":
    raise SystemExit(main())
