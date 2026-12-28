"""Fetch a small public FLEURS kk_kz test sample, not the entire corpus.
Audio/text: google/fleurs, CC BY 4.0. No user recordings are uploaded.
"""
import csv
import io
import json
from pathlib import Path
import tarfile
import urllib.request

out = Path(__file__).resolve().parents[1] / 'build/kk-asr/test_audio'
out.mkdir(parents=True, exist_ok=True)
base = 'https://huggingface.co/datasets/google/fleurs/resolve/main/data/kk_kz/'
tsv = urllib.request.urlopen(base + 'test.tsv').read().decode()
rows = {r[1]: r for r in csv.reader(io.StringIO(tsv), delimiter='\t')}
selected = []
with urllib.request.urlopen(base + 'audio/test.tar.gz') as response:
    with tarfile.open(fileobj=response, mode='r|gz') as archive:
        for member in archive:
            name = Path(member.name).name
            if not member.isfile() or name not in rows:
                continue
            (out / name).write_bytes(archive.extractfile(member).read())
            selected.append({'file': name, 'row': rows[name]})
            if len(selected) == 5:
                break
(out / 'references.json').write_text(json.dumps(selected, ensure_ascii=False, indent=2), encoding='utf-8')
print(json.dumps(selected, ensure_ascii=False))
