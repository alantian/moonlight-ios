import hashlib
import os
import stat
import sys
import tempfile
import urllib.request
import zipfile
import shutil

ORGANIZATION = "moonlight-stream"
PREBUILT_REPO = "moonlight-mobile-deps"
TAG = "v1"
ASSET_NAME = "moonlight-apple-deps.zip"

# SHA-256 of ASSET_NAME for each TAG. Release assets can be replaced after
# publication, so the download is verified against this pinned hash before
# anything is extracted. Update this when bumping TAG.
ASSET_SHA256 = {
    "v1": "b155c4a5140d8331ef63674229cd813dc4ab64ae775f32f106459a42bdfac87c",
}


def verify_sha256(archive_path, expected):
    sha256 = hashlib.sha256()
    with open(archive_path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            sha256.update(chunk)
    actual = sha256.hexdigest()
    if actual != expected:
        raise RuntimeError(f"SHA-256 mismatch for {ASSET_NAME}: expected {expected}, got {actual}")


def check_inside(target_real, path, name):
    if os.path.commonpath([target_real, os.path.realpath(path)]) != target_real:
        raise RuntimeError(f"Unsafe path in zip archive: {name}")


def extract_zip(archive_path, target_dir):
    target_real = os.path.realpath(target_dir)
    with zipfile.ZipFile(archive_path, "r") as zip_ref:
        # Create symlinks only after all regular files and directories have
        # been written, so nothing in the archive is written through a link.
        links = []
        for info in zip_ref.infolist():
            dest_path = os.path.join(target_dir, info.filename)
            check_inside(target_real, dest_path, info.filename)

            mode = info.external_attr >> 16
            if stat.S_ISLNK(mode):
                links.append(info)
            elif info.is_dir():
                os.makedirs(dest_path, exist_ok=True)
            else:
                os.makedirs(os.path.dirname(dest_path), exist_ok=True)
                with zip_ref.open(info, "r") as src, open(dest_path, "wb") as dst:
                    shutil.copyfileobj(src, dst)
                perms = stat.S_IMODE(mode)
                if perms:
                    os.chmod(dest_path, perms)

        for info in links:
            dest_path = os.path.join(target_dir, info.filename)
            link_target = zip_ref.read(info.filename).decode("utf-8")
            if os.path.isabs(link_target):
                raise RuntimeError(f"Unsafe symlink in zip archive: {info.filename} -> {link_target}")
            check_inside(target_real, os.path.dirname(dest_path), info.filename)
            check_inside(target_real, os.path.join(os.path.dirname(dest_path), link_target), info.filename)
            os.makedirs(os.path.dirname(dest_path), exist_ok=True)
            if os.path.lexists(dest_path):
                raise RuntimeError(f"Duplicate path in zip archive: {info.filename}")
            os.symlink(link_target, dest_path)

        # A link may resolve differently once later links exist, so check
        # all of them again against the final tree.
        for info in links:
            check_inside(target_real, os.path.join(target_dir, info.filename), info.filename)


def download_and_extract():
    repo_root = os.path.dirname(os.path.abspath(__file__))
    target_dir = os.path.join(repo_root, "libs")
    url = f"https://github.com/{ORGANIZATION}/{PREBUILT_REPO}/releases/download/{TAG}/{ASSET_NAME}"

    with tempfile.TemporaryDirectory() as tmp_dir:
        archive_path = os.path.join(tmp_dir, ASSET_NAME)

        print(f"Downloading {ASSET_NAME}...", flush=True)
        try:
            with urllib.request.urlopen(url, timeout=30) as response, open(archive_path, "wb") as out_file:
                shutil.copyfileobj(response, out_file, length=1024 * 1024)
        except Exception as e:
            print(f"Download failed: {e}", flush=True)
            sys.exit(1)

        try:
            verify_sha256(archive_path, ASSET_SHA256[TAG])
        except Exception as e:
            print(f"Verification failed: {e}", flush=True)
            sys.exit(1)

        if os.path.exists(target_dir):
            print("Cleaning target directory...", flush=True)
            shutil.rmtree(target_dir)

        os.makedirs(target_dir, exist_ok=True)

        print(f"Extracting {ASSET_NAME}...", flush=True)
        extract_zip(archive_path, target_dir)

    print("Dependencies successfully deployed", flush=True)


if __name__ == "__main__":
    download_and_extract()
