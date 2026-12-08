#!/usr/bin/env python3
"""make-prompts.py — generate the FitFoodPrep IVR prompts with ElevenLabs and install them for Asterisk.

Run on the server:   sudo python3 make-prompts.py
  asks for: ElevenLabs API key (hidden), German voice ID, Polish voice ID (Enter = same as German)
Writes 8 kHz / 16-bit / mono WAV files to /opt/voice-lab/asterisk/sounds/ — Asterisk uses them on the next call.
Bilingual prompts: the German part is spoken by the German voice, the Polish part by the Polish voice.
"""
import getpass, io, json, os, shutil, subprocess, sys, urllib.error, urllib.request, wave

OUT_DIR = "/opt/voice-lab/asterisk/sounds"
API = os.environ.get("ELEVEN_API_BASE", "https://api.elevenlabs.io")
MODEL = "eleven_multilingual_v2"
RATE = 8000
PAUSE_MS = 400

# name -> list of (language, text); edit the texts here and re-run.
# Write key numbers as words: "die 1." is read as an ordinal ("die erste"), "wciśnij 1." as "pierwszy".
PROMPTS = {
    "ffp-notice": [
        ("de", "Willkommen bei FitFoodPrep. Sie sprechen gleich mit einem KI-Assistenten. "
               "Das Gespräch wird zur Bearbeitung Ihres Anliegens verarbeitet."),
        ("pl", "Witamy w FitFoodPrep. Za chwilę połączymy z asystentem AI. "
               "Rozmowa jest przetwarzana w celu obsługi zgłoszenia."),
    ],
    "ffp-language-menu": [
        ("de", "Für Deutsch drücken Sie die Eins."),
        ("pl", "Po polsku naciśnij dwójkę."),
    ],
    "ffp-topic-de": [
        ("de", "Für eine Bestellung drücken Sie die Eins. "
               "Bei Problemen mit einer Lieferung oder bei einer Reklamation drücken Sie die Zwei."),
    ],
    "ffp-topic-pl": [
        ("pl", "Aby złożyć zamówienie, naciśnij jedynkę. "
               "W sprawie problemu z dostawą lub reklamacji naciśnij dwójkę."),
    ],
    "ffp-callback": [
        ("de", "Leider ist gerade niemand frei. Eine Kollegin ruft Sie zurück."),
        ("pl", "Niestety wszyscy konsultanci są zajęci. Oddzwonimy do Ciebie."),
    ],
}


def tts(text, voice, key, fmt):
    req = urllib.request.Request(
        "%s/v1/text-to-speech/%s?output_format=%s" % (API, voice, fmt),
        data=json.dumps({"text": text, "model_id": MODEL}).encode(),
        headers={"xi-api-key": key, "Content-Type": "application/json", "Accept": "*/*"}, method="POST")
    with urllib.request.urlopen(req, timeout=60) as r:
        return r.read()


def to_pcm8k(text, voice, key):
    """Return raw 16-bit mono PCM at 8 kHz. Tries ElevenLabs pcm_8000 first, falls back to MP3 + sox."""
    try:
        return tts(text, voice, key, "pcm_8000")
    except urllib.error.HTTPError as e:
        if e.code in (401, 403):
            raise
        print("      pcm_8000 not accepted (%s) - falling back to MP3 + sox" % e.code)
    if not shutil.which("sox"):
        subprocess.run(["apt-get", "install", "-y", "-qq", "sox", "libsox-fmt-mp3"], check=True)
    mp3 = tts(text, voice, key, "mp3_44100_128")
    return subprocess.run(["sox", "-t", "mp3", "-", "-t", "raw", "-r", str(RATE), "-c", "1", "-b", "16",
                           "-e", "signed-integer", "-"], input=mp3, capture_output=True, check=True).stdout


def main():
    if os.geteuid() != 0:
        sys.exit("Run with sudo")
    if not os.path.isdir(OUT_DIR):
        sys.exit("%s not found - run 03-voice-core.sh first" % OUT_DIR)
    key = os.environ.get("ELEVENLABS_API_KEY") or getpass.getpass("ElevenLabs API key (hidden): ").strip()
    voice_de = os.environ.get("VOICE_DE") or input("German voice ID (e.g. Lena's voice): ").strip()
    voice_pl = os.environ.get("VOICE_PL") or input("Polish voice ID (Enter = same as German): ").strip() or voice_de
    if not key or not voice_de:
        sys.exit("API key and voice ID are required")
    voices = {"de": voice_de, "pl": voice_pl}
    st = os.stat(OUT_DIR)
    silence = b"\x00\x00" * (RATE * PAUSE_MS // 1000)
    chars = 0
    for name, parts in PROMPTS.items():
        print(">>> %s" % name)
        pcm = b""
        for i, (lang, text) in enumerate(parts):
            chars += len(text)
            try:
                chunk = to_pcm8k(text, voices[lang], key)
            except urllib.error.HTTPError as e:
                body = e.read().decode(errors="replace")[:300]
                sys.exit("    ElevenLabs error %s: %s" % (e.code, body))
            pcm += (silence if i else b"") + chunk
        path = os.path.join(OUT_DIR, name + ".wav")
        with wave.open(path, "wb") as w:
            w.setnchannels(1); w.setsampwidth(2); w.setframerate(RATE); w.writeframes(pcm)
        os.chown(path, st.st_uid, st.st_gid); os.chmod(path, 0o640)
        print("    %s  %.1f s" % (path, len(pcm) / 2 / RATE))
    print("\nDone: %d prompts, about %d characters of ElevenLabs credit used." % (len(PROMPTS), chars))
    print("Test: call 22 123 45 67, or 100 from MicroSIP (agent1). No restart needed.")


if __name__ == "__main__":
    main()
