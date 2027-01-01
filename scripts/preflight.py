#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
推代码前的自查（不编译，纯读文本，几秒钟跑完）。

专治这几种「等 40 分钟构建完才发现」的低级错：
  1. 版本号两处不一致（project.yml 和 GitHub Actions 里各写一个）
  2. 代码里写死的 bundle id 和 project.yml 对不上
  3. 新加的 .swift 文件不在编译目录里（会报找不到符号）
  4. 枚举加了新 case，某个 switch 忘了补分支（会报 switch must be exhaustive）
  5. project.yml 引用了 Info.plist 但仓库里没有、也没让 xcodegen 生成

用法：
    python3 scripts/preflight.py            # 检查当前仓库（自动往上找 project.yml）
    python3 scripts/preflight.py --quiet    # 只打问题，通过项不打印
    python3 scripts/preflight.py --root DIR # 指定目录
退出码 0 表示没问题，1 表示有问题。

查不出来的东西（别指望它）：
  · 语法错、类型不匹配（要真编译才知道）
  · 逻辑写错（能编译但行为不对）
  · 改了方法签名、别处还在用旧写法（跨文件调用关系它不跟）
它只挡「一眼能看出来但构建要跑 40 分钟才知道」的那类错。
"""

from __future__ import annotations

import argparse
import os
import re
import sys
from pathlib import Path


# ---------- 输出 ----------

class Report:
    def __init__(self, quiet: bool = False) -> None:
        self.quiet = quiet
        self.errors: list[str] = []
        self.warnings: list[str] = []
        self.passes: list[str] = []
        self.pending: str | None = None

    def section(self, name: str) -> None:
        # 先挂起，真有一条输出时才打标题，免得出现空段落
        self.pending = name

    def _flush_section(self) -> None:
        if self.pending is None:
            return
        if not self.quiet:
            print(f"\n— {self.pending} —")
        self.pending = None

    def ok(self, text: str) -> None:
        self._flush_section()
        self.passes.append(text)
        if not self.quiet:
            print(f"  \033[32m✓\033[0m {text}")

    def warn(self, text: str) -> None:
        self._flush_section()
        self.warnings.append(text)
        print(f"  \033[33m!\033[0m {text}")

    def error(self, text: str) -> None:
        self._flush_section()
        self.errors.append(text)
        print(f"  \033[31m✗\033[0m {text}")

    def finish(self) -> int:
        print()
        if self.errors:
            print(f"结果：{len(self.errors)} 个问题必须先修，别推。")
            for item in self.errors:
                print(f"  · {item}")
            return 1
        if self.warnings:
            print(f"结果：可以推，但有 {len(self.warnings)} 条提醒看一眼。")
            return 0
        count = len(self.passes)
        print(f"结果：全部通过（{count} 项）。")
        return 0


# ---------- 读文件 ----------

def read(path: Path) -> str:
    try:
        return path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return ""


def find_project_root(start: Path) -> Path | None:
    for folder in [start, *start.parents]:
        if (folder / "project.yml").is_file():
            return folder
    # 常见布局：仓库根下还有个同名目录
    for child in start.iterdir() if start.is_dir() else []:
        if child.is_dir() and (child / "project.yml").is_file():
            return child
    return None


def yaml_scalar(text: str, key: str) -> str | None:
    match = re.search(rf"^\s*{re.escape(key)}\s*:\s*(.+)$", text, re.MULTILINE)
    if not match:
        return None
    value = match.group(1).strip()
    value = value.split(" #")[0].strip()
    return value.strip("\"'") or None


def yaml_list(text: str, key: str) -> list[str]:
    """抓所有同名 YAML 列表键（缩进 `- foo` 形式），多个 target 都算。"""
    items: list[str] = []
    for match in re.finditer(rf"^(\s*){re.escape(key)}\s*:\s*$", text, re.MULTILINE):
        base_indent = len(match.group(1))
        for line in text[match.end():].splitlines():
            if not line.strip() or line.strip().startswith("#"):
                continue
            indent = len(line) - len(line.lstrip())
            if indent <= base_indent:
                break
            item = line.strip()
            if item.startswith("- "):
                items.append(item[2:].strip().strip("\"'"))
    return items


# ---------- 各项检查 ----------

def check_versions(root: Path, report: Report) -> None:
    report.section("版本号")
    project = read(root / "project.yml")
    project_version = yaml_scalar(project, "MARKETING_VERSION")
    project_build = yaml_scalar(project, "CURRENT_PROJECT_VERSION")

    workflow_files = sorted((root / ".github" / "workflows").glob("*.yml"))
    workflow_files += sorted((root / ".github" / "workflows").glob("*.yaml"))

    bad = False
    for path in workflow_files:
        text = read(path)
        # xcodebuild ... MARKETING_VERSION="2.0.4"
        for match in re.finditer(r'MARKETING_VERSION\s*[=:]\s*"?([0-9][0-9A-Za-z.\-]*)"?', text):
            value = match.group(1)
            if project_version and value != project_version:
                report.error(
                    f"{path.name} 里写的版本号是 {value}，project.yml 里是 {project_version}；"
                    "两处必须同一个，否则包里还是旧版本号"
                )
                bad = True
        for match in re.finditer(r'CURRENT_PROJECT_VERSION\s*[=:]\s*"?([0-9][0-9A-Za-z.\-]*)"?', text):
            value = match.group(1)
            if project_build and value.isdigit() and project_build.isdigit() and value != project_build:
                # workflow 常用 $BUILD 自增，只有写死数字才算冲突
                report.warn(
                    f"{path.name} 里把构建号写死成 {value}，project.yml 里是 {project_build}；"
                    "如果是有意自增可以忽略"
                )

    if project_version:
        if bad:
            return
        report.ok(f"版本号一致：{project_version}（project.yml 与 Actions 配置）")
    else:
        report.warn("project.yml 里没找到 MARKETING_VERSION")


def check_bundle_id(root: Path, report: Report) -> None:
    report.section("包名")
    project = read(root / "project.yml")
    bundle_id = yaml_scalar(project, "PRODUCT_BUNDLE_IDENTIFIER")
    if not bundle_id:
        report.warn("project.yml 里没找到 PRODUCT_BUNDLE_IDENTIFIER")
        return

    # 代码和 Info.plist 里出现的其它 com.xxx.yyy 字面量，可能是抄错的旧包名
    pattern = re.compile(r'"((?:com|org|net)\.[A-Za-z0-9.\-]{4,})"')
    seen: dict[str, list[str]] = {}
    for path in sorted(root.rglob("*.swift")):
        if "/.work/" in str(path):
            continue
        text = read(path)
        for literal in pattern.findall(text):
            if literal == bundle_id:
                continue
            # 允许同前缀的子项（比如 com.x.y.widget / com.x.y.shortcut.resume）
            if literal.startswith(bundle_id) or literal.startswith(bundle_id.rsplit(".", 1)[0] + "."):
                continue
            seen.setdefault(literal, []).append(str(path.relative_to(root)))

    if seen:
        for literal, files in seen.items():
            where = ", ".join(sorted(set(files))[:3])
            report.warn(
                f'代码里写死的包名 "{literal}" 和 project.yml 的 {bundle_id} 不是一家的（{where}）；'
                "如果是拿来比对/校验的，务必用前缀判断别写死"
            )
    else:
        report.ok(f"包名一致：{bundle_id}（代码里没有别的硬编码包名）")


def check_sources(root: Path, report: Report) -> None:
    report.section("编译范围")
    project = read(root / "project.yml")
    sources = [item for item in yaml_list(project, "sources") if not item.startswith("path:")]
    if not sources:
        report.warn("project.yml 里没读到 sources 目录，跳过「新文件有没有进编译」检查")
        return

    include_dirs = [item.rstrip("/") for item in sources if not item.endswith((".yml", ".yaml", ".plist"))]
    missing: list[str] = []
    for path in sorted(root.rglob("*.swift")):
        rel = path.relative_to(root)
        if any(part in {".build", "build", "DerivedData"} for part in rel.parts):
            continue
        if not any(str(rel).startswith(folder + "/") for folder in include_dirs):
            missing.append(str(rel))

    if missing:
        for item in missing[:8]:
            report.error(f"{item} 不在 project.yml 的 sources 目录里，编译时会找不到它")
        if len(missing) > 8:
            report.error(f"……还有 {len(missing) - 8} 个文件同样不在编译范围")
    else:
        report.ok(f"编译范围正常：{len(include_dirs)} 个目录，仓库里所有 .swift 都在里面")


def strip_comments_and_strings(text: str) -> str:
    """把注释和字符串内容挖空，避免里面的括号干扰配对。"""
    out: list[str] = []
    i = 0
    length = len(text)
    while i < length:
        char = text[i]
        if char == "/" and i + 1 < length and text[i + 1] == "/":
            while i < length and text[i] != "\n":
                i += 1
        elif char == "/" and i + 1 < length and text[i + 1] == "*":
            i += 2
            while i + 1 < length and not (text[i] == "*" and text[i + 1] == "/"):
                i += 1
            i += 2
        elif char == '"':
            i += 1
            while i < length and text[i] != '"':
                if text[i] == "\\":
                    i += 1
                i += 1
            i += 1
            out.append('""')
        else:
            out.append(char)
            i += 1
    return "".join(out)


def enum_cases(text: str, name: str) -> list[str] | None:
    """找出 `enum Name ... { case a; case b }` 里的 case 名。"""
    match = re.search(rf"\benum\s+{re.escape(name)}\b[^{{]*{{", text)
    if not match:
        return None
    start = match.end() - 1
    depth = 0
    end = start
    for index in range(start, len(text)):
        if text[index] == "{":
            depth += 1
        elif text[index] == "}":
            depth -= 1
            if depth == 0:
                end = index
                break
    body = text[start:end]

    cases: list[str] = []
    # 一行一个 case（Swift 枚举基本都这么写），别跨行贪婪
    for line in body.splitlines():
        line = line.strip()
        match = re.match(r"^(?:indirect\s+)?case\s+(.+)$", line)
        if not match:
            continue
        rest = match.group(1)
        # switch 里的 `case .account: return Color(red:.., green:..)` 也以 case 开头，
        # 但它不是枚举定义，带点、带 return、带括号参数，一律不算
        if rest.lstrip().startswith(".") or "return" in rest:
            continue
        rest = re.sub(r"\([^)]*\)", "", rest).split("=")[0]
        for item in rest.split(","):
            item = item.strip()
            if re.fullmatch(r"[A-Za-z_]\w*", item):
                cases.append(item)
    result: list[str] = []
    for item in cases:
        if item not in result:
            result.append(item)
    return result or None


def collect_case_labels(body: str) -> set[str]:
    """把 `case .a:`, `case .a, .b:`, `case let .c(x):` 里的 case 名全收下来。"""
    labels: set[str] = set()
    for match in re.finditer(r"\bcase\s+([^:{}]{1,400}?):", body, re.DOTALL):
        segment = match.group(1)
        labels |= set(re.findall(r"\.([A-Za-z_]\w*)", segment))
    return labels


def switch_blocks(text: str) -> list[tuple[str, str]]:
    """把所有 switch 块切成 (头部, 块内容)。"""
    blocks: list[tuple[str, str]] = []
    for match in re.finditer(r"\bswitch\b", text):
        brace = text.find("{", match.end())
        if brace < 0:
            continue
        depth = 0
        end = brace
        for index in range(brace, len(text)):
            if text[index] == "{":
                depth += 1
            elif text[index] == "}":
                depth -= 1
                if depth == 0:
                    end = index
                    break
        body = text[brace:end + 1]
        # 嵌套的 switch 整段剥掉，只看这一层自己的 case
        while True:
            inner = re.search(r"\bswitch\b", body[1:])
            if not inner:
                break
            inner_start = 1 + inner.start()
            inner_brace = body.find("{", inner_start)
            if inner_brace < 0:
                break
            depth_inner = 0
            inner_end = len(body) - 1
            for index in range(inner_brace, len(body)):
                if body[index] == "{":
                    depth_inner += 1
                elif body[index] == "}":
                    depth_inner -= 1
                    if depth_inner == 0:
                        inner_end = index
                        break
            body = body[:inner_start] + body[inner_end + 1:]
        blocks.append((text[match.end():brace], body))
    return blocks


def switch_subject(head: str) -> str | None:
    """`switch self.part {` 的 head 是 ` self.part `，取最后一个标识符"""
    expr = head.strip().rstrip("({").strip()
    tail = re.search(r"([A-Za-z_]\w*)\s*$", expr)
    return tail.group(1) if tail else None


def declared_type(text: str, name: str) -> str | None:
    """同一个文件里 `name: SomeType` 或 `var name: SomeType` 的类型"""
    for pattern in (rf"\b{name}\s*:\s*([A-Z][A-Za-z0-9_]*)",
                    rf"\b(?:var|let)\s+{name}\s*:\s*([A-Z][A-Za-z0-9_]*)"):
        match = re.search(pattern, text)
        if match:
            return match.group(1)
    return None


def check_switch_exhaustive(root: Path, report: Report) -> None:
    report.section("switch 覆盖")
    files = [path for path in sorted(root.rglob("*.swift"))
             if not any(part in {".build", "build", "DerivedData"} for part in path.relative_to(root).parts)]
    cleaned: dict[Path, str] = {}
    enums: dict[str, list[str]] = {}

    for path in files:
        text = strip_comments_and_strings(read(path))
        cleaned[path] = text
        for match in re.finditer(r"\benum\s+([A-Za-z_]\w*)\b", text):
            name = match.group(1)
            cases = enum_cases(text, name)
            if cases and len(cases) >= 2:
                enums[name] = cases

    if not enums:
        report.warn("没识别到带 case 的枚举，跳过 switch 覆盖检查")
        return

    problems: list[str] = []
    for path, text in cleaned.items():
        rel = path.relative_to(root)
        for head, body in switch_blocks(text):
            if re.search(r"\bdefault\b", body):
                continue
            listed = collect_case_labels(body)
            if not listed:
                continue
            if len(listed) < 2:
                continue  # 只有一个分支的 switch 基本是特例，不猜了

            # 先看 switch 的是哪个变量，再回文件里找它的类型，认准类型才检查。
            # 不同枚举常有同名 case（netease / qq / hires 这些），光靠名字猜会误报。
            subject = switch_subject(head)
            kind = declared_type(text, subject) if subject else None
            candidates = {kind: enums[kind]} if kind in enums else {}
            if not candidates:
                continue

            for name, cases in candidates.items():
                # 同一文件里常有另一个同名变量（也叫 part / value），类型全猜错。
                # 只要 switch 里有两个以上标签根本不属于这个枚举，就认定不是它，别瞎报。
                unknown = [item for item in listed if item not in cases]
                if len(unknown) >= 2:
                    continue
                missing = [item for item in cases if item not in listed]
                if missing:
                    problems.append(
                        f"{rel} 里的 switch（{subject}）：枚举 {name} 有 "
                        f"{', '.join(missing)} 但这里没有分支，也没写 default（会编译失败）"
                    )
                break

    if problems:
        for item in problems:
            report.error(item)
    else:
        report.ok(f"switch 覆盖正常：扫了 {len(enums)} 个枚举，没有漏分支") 


def check_plist(root: Path, report: Report) -> None:
    report.section("Info.plist")
    project = read(root / "project.yml")
    match = re.search(r"^\s*path\s*:\s*(\S+\.plist)\s*$", project, re.MULTILINE)
    if not match:
        # 没有 info: path: 就是交给 xcodegen 默认生成，不用管
        return
    target = root / match.group(1)
    if target.is_file():
        report.ok(f"Info.plist 在位：{match.group(1)}")
        return
    # 有 info: 段说明这个 plist 是 xcodegen 每次构建现生成的，仓库里本来就不该有
    if re.search(r"^\s*info\s*:\s*$", project, re.MULTILINE):
        return
    report.warn(f"project.yml 指向的 {match.group(1)} 不在仓库里，也没有 info: 让它自动生成")


# ---------- 入口 ----------

def main() -> int:
    parser = argparse.ArgumentParser(description="推代码前的自查")
    parser.add_argument("--quiet", action="store_true", help="只打印问题")
    parser.add_argument("--root", default=None, help="仓库根目录，默认自动找")
    args = parser.parse_args()

    start = Path(args.root).resolve() if args.root else Path.cwd().resolve()
    root = find_project_root(start)
    if root is None:
        print("没找到 project.yml，这个目录不是一个 iOS 工程（或者在仓库根上层）")
        return 2

    print(f"检查目录：{root}")
    report = Report(quiet=args.quiet)

    check_versions(root, report)

    check_bundle_id(root, report)

    check_sources(root, report)

    check_switch_exhaustive(root, report)

    check_plist(root, report)

    return report.finish()


if __name__ == "__main__":
    sys.exit(main())
