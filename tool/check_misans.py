"""生成并验证保留完整字形覆盖的 MiSans TTF。"""

import argparse
from pathlib import Path
from tempfile import TemporaryDirectory
import unicodedata

from fontTools.subset import main as pyftsubset
from fontTools.ttLib import TTFont


ROOT = Path(__file__).resolve().parents[1]
FONT = ROOT / "assets/fonts/MiSans-Regular.ttf"
SAMPLES = {
    "番剧名": "葬送的芙莉莲 薬屋のひとりごと ぼっち・ざ・ろっく！ 鬼滅の刃",
    "UP 主名": "哔哩哔哩番剧 泛式 瓶子君152 墨鳶 龘",
    "弹幕": "前方高能！哈哈哈，爷青回～泪目，泪腺崩了！好耶！2333",
}


def gb2312_characters():
    characters = set()
    for high in range(0xA1, 0xF8):
        for low in range(0xA1, 0xFF):
            pair = bytes((high, low)).decode("gb2312", errors="ignore")
            characters.update(pair)
    return characters


def unicode_tables(font):
    tables = {}
    for table in font["cmap"].tables:
        if table.isUnicode():
            key = (table.platformID, table.platEncID, table.language, table.format)
            if table.format == 14:
                tables[key] = {
                    selector: [
                        (character, None if glyph is None else font.getGlyphID(glyph))
                        for character, glyph in entries
                    ]
                    for selector, entries in table.uvsDict.items()
                }
            else:
                tables[key] = {
                    character: font.getGlyphID(glyph)
                    for character, glyph in table.cmap.items()
                }
    return tables


def check(original, optimized):
    with TTFont(original) as before, TTFont(optimized) as after:
        if unicode_tables(before) != unicode_tables(after):
            raise SystemExit("Unicode cmap 或变体选择符映射发生变化")
        if len(before.getGlyphOrder()) != len(after.getGlyphOrder()):
            raise SystemExit("字体字形数量发生变化")
        if before["name"].getDebugName(1) != after["name"].getDebugName(1):
            raise SystemExit("字体家族名发生变化")
        available = {chr(codepoint) for codepoint in after.getBestCmap()}

    ui_characters = {
        char
        for source in (ROOT / "lib").rglob("*.dart")
        for char in source.read_text(encoding="utf-8-sig")
        if ord(char) > 127 and unicodedata.category(char)[0] in "LNP"
    }
    required = {chr(codepoint) for codepoint in range(0x20, 0x7F)}
    required.update("，。！？；：、“”‘’「」『』《》【】（）…—～·￥")
    gb2312 = gb2312_characters()
    required.update(char for char in gb2312 if "\u4e00" <= char <= "\u9fff")
    if missing := required - available:
        raise SystemExit(f"常用字符缺失：{''.join(sorted(missing))}")
    print(f"字体字节：{original.stat().st_size} → {optimized.stat().st_size}")
    print(f"Unicode cmap：{len(available)} 个码点，所有映射与原字体相同")
    groups = {
        "GB2312": gb2312,
        "汉字、常用标点与 ASCII": required,
        "Dart 源码中的非 ASCII 字母、数字和标点": ui_characters,
        **{label: set(sample.replace(" ", "")) for label, sample in SAMPLES.items()},
    }
    for label, characters in groups.items():
        missing = characters - available
        print(f"{label}：{len(characters) - len(missing)}/{len(characters)}")
        if missing:
            print("  原字体也缺失：" + " ".join(
                f"{char} (U+{ord(char):04X})" for char in sorted(missing)
            ))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("original", type=Path, help="原始 MiSans-Regular.ttf")
    parser.add_argument("--font", type=Path, default=FONT, help="待验证或生成的 TTF")
    parser.add_argument("--write", action="store_true", help="使用 pyftsubset 生成 TTF")
    args = parser.parse_args()
    if args.original.resolve() == args.font.resolve():
        parser.error("原始字体和输出路径必须不同")
    if args.write:
        with TemporaryDirectory(dir=args.font.parent) as directory:
            candidate = Path(directory) / args.font.name
            pyftsubset([
                str(args.original), "--glyphs=*", "--layout-features=*",
                "--notdef-outline", "--name-IDs=*", "--name-languages=*",
                "--name-legacy", f"--output-file={candidate}",
            ])
            check(args.original, candidate)
            candidate.replace(args.font)
    else:
        check(args.original, args.font)


if __name__ == "__main__":
    main()
