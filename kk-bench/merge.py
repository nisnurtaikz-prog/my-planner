# ZIP-ы из recorder.html → одна плоская папка WAV + refs.json для бенча.
# python kk-bench/merge.py <папка-вывода> kk-bench_a.zip kk-bench_b.zip ...
# Дальше: adb push <папка>/*.wav в asr-test, probe → results.json, tool/kk_bench_score.dart refs.json results.json
import json, sys, zipfile
from pathlib import Path

sys.stdout.reconfigure(encoding="utf-8")
out = Path(sys.argv[1]); out.mkdir(parents=True, exist_ok=True)
refs = {}
for zp in sys.argv[2:]:
    with zipfile.ZipFile(zp) as z:
        for name in z.namelist():
            if name.endswith("manifest.jsonl"):
                for line in z.read(name).decode("utf-8").splitlines():
                    if line.strip():
                        r = json.loads(line); refs[r["file"]] = r
            elif name.endswith(".wav"):
                (out / Path(name).name).write_bytes(z.read(name))  # имя спикер_id уникально — папки не нужны
missing = [f for f in refs if not (out / f).exists()]
assert not missing, f"нет WAV для: {missing}"
(out / "refs.json").write_text(json.dumps(list(refs.values()), ensure_ascii=False, indent=1), encoding="utf-8")
print(f"{len(refs)} записей, папка: {out}")
