"""Synthetic smoke-test phrases (Microsoft Edge TTS); not an accuracy benchmark.
Requires edge-tts and imageio-ffmpeg. No real recordings are uploaded.
"""
import asyncio
import json
from pathlib import Path
import subprocess
import edge_tts
import imageio_ffmpeg

OUT = Path(__file__).resolve().parents[1] / 'build/kk-asr/test_audio'
PHRASES = [
    'Сағат тоғызда дәрігерге бару',
    'Есте сақтау керек, ертең кітап сатып алу',
    'Жазып қой, ертең сағат тоғызда дәрігерге бару',
]

async def main():
    refs = []
    for voice in ['kk-KZ-AigulNeural', 'kk-KZ-DauletNeural']:
        for i, text in enumerate(PHRASES):
            name = f'synthetic-{voice}-{i}'
            mp3 = OUT / (name + '.mp3')
            await edge_tts.Communicate(text, voice).save(str(mp3))
            subprocess.run([imageio_ffmpeg.get_ffmpeg_exe(), '-y', '-loglevel', 'error', '-i', str(mp3),
                            '-ar', '16000', '-ac', '1', str(OUT / (name + '.wav'))], check=True)
            refs.append({'file': name + '.wav', 'text': text, 'voice': voice})
    (OUT / 'synthetic-references.json').write_text(json.dumps(refs, ensure_ascii=False, indent=2), encoding='utf-8')

asyncio.run(main())
