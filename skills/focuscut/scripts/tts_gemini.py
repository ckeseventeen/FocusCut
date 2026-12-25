#!/usr/bin/env python3
"""FocusCut 可插拔 TTS 配音适配脚本：优先调用 gemini-api tts，离线/未登录时自动回退 macOS say。

示例用法（配合 DemoScript voiceover.commandTemplate）：
  python3 skills/focuscut/scripts/tts_gemini.py --text {text} --voice {voice} --language {language} --out {output}
"""
import argparse
import os
import shutil
import subprocess
import sys
import tempfile


def run_gemini_tts(text: str, out_path: str, voice: str, language: str) -> bool:
    gemini_bin = shutil.which("gemini-api")
    if not gemini_bin:
        return False
    cmd = [gemini_bin, "tts", text, "--out", out_path]
    if voice:
        cmd += ["--voice", voice]
    if language:
        cmd += ["--language", language]
    proc = subprocess.run(cmd, capture_output=True, text=True)
    return proc.returncode == 0 and os.path.exists(out_path) and os.path.getsize(out_path) > 44


def run_macos_say(text: str, out_path: str, voice: str) -> bool:
    with tempfile.NamedTemporaryFile(suffix=".aiff", delete=False) as tmp:
        aiff_path = tmp.name
    try:
        say_cmd = ["/usr/bin/say"]
        if voice and voice.lower() not in {"kore", "puck", "aoede", "charon", "fenrir"}:
            say_cmd += ["-v", voice]
        say_cmd += ["-o", aiff_path, text]
        r1 = subprocess.run(say_cmd, capture_output=True, text=True)
        if r1.returncode != 0:
            return False
        r2 = subprocess.run(
            ["/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI24@48000", "-c", "1", aiff_path, out_path],
            capture_output=True,
            text=True,
        )
        return r2.returncode == 0 and os.path.exists(out_path)
    finally:
        if os.path.exists(aiff_path):
            os.remove(aiff_path)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--text", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--voice", default="Kore")
    parser.add_argument("--language", default="zh-CN")
    parser.add_argument("--no-fallback", action="store_true")
    args = parser.parse_args()

    os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
    if run_gemini_tts(args.text, args.out, args.voice, args.language):
        return 0
    if not args.no_fallback and run_macos_say(args.text, args.out, args.voice):
        return 0
    sys.stderr.write("TTS 合成失败（gemini-api 不可用且回退失败）\n")
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
