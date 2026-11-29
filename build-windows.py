"""Build the Windows release from this repository's install manifest."""

import hashlib
import json
from pathlib import Path, PurePosixPath
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo


def main():
    root = Path(__file__).resolve().parent
    app = root / "gpt-niang-usage"
    package = json.loads((app / "package.json").read_text(encoding="utf-8"))
    plugin = json.loads((app / ".codex-plugin/plugin.json").read_text(encoding="utf-8"))
    if (package["name"], package["version"]) != (plugin["name"], plugin["version"]):
        raise ValueError("The package and plugin manifests disagree.")
    version = package["version"]

    install_files = json.loads((app / "runtime/install-files.json").read_text(encoding="utf-8"))
    if len(set(install_files)) != len(install_files):
        raise ValueError("The install manifest contains duplicate paths.")
    commands = ("安装GPT娘.cmd", "打开GPT娘.cmd", "停用GPT娘.cmd")
    root_files = (".agents/plugins/marketplace.json", "README.md", "LICENSE", "更新记录.md", "检测套餐.cmd", *commands)
    app_files = (
        *install_files, *commands, "README.md", "LICENSE",
        "assets/CHARACTER-NOTICE.txt", "assets/生成说明.md", "assets/quotes-LICENSE.txt",
    )
    payload = {}
    for base, names in ((root, root_files), (app, app_files)):
        for name in names:
            relative = PurePosixPath(name)
            if relative.is_absolute() or ".." in relative.parts:
                raise ValueError(f"Invalid package path: {name}")
            file = base / relative
            if not file.resolve().is_relative_to(base) or not file.is_file():
                raise ValueError(f"Missing or invalid package file: {name}")
            payload[file.relative_to(root).as_posix()] = file.read_bytes()

    dist = root / "dist"
    dist.mkdir(exist_ok=True)
    archive = dist / f"dragon-niang-v{version}-windows.zip"
    with ZipFile(archive, "w", ZIP_DEFLATED, compresslevel=9) as output:
        for name, contents in sorted(payload.items()):
            entry = ZipInfo(f"GPT娘额度挂件/{name}", date_time=(2026, 1, 1, 0, 0, 0))
            entry.compress_type = ZIP_DEFLATED
            entry.external_attr = 0o100644 << 16
            output.writestr(entry, contents, compresslevel=9)
    digest = hashlib.sha256(archive.read_bytes()).hexdigest()
    (dist / "SHA256SUMS.txt").write_text(f"{digest}  {archive.name}\n", encoding="utf-8", newline="\n")
    print(f"{archive.name}, {len(payload)} files, SHA256 {digest}")


if __name__ == "__main__":
    main()
