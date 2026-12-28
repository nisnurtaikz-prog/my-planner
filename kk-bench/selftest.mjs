// Проверяет ZIP/WAV-кодер из recorder.html и генерирует phrases.tsv из того же списка фраз.
import { readFileSync, writeFileSync } from "node:fs";
const html = readFileSync(new URL("./recorder.html", import.meta.url), "utf8");
const pure = html.split("// PURE-START")[1].split("// PURE-END")[0].replace(/^.*\n/, "");
const phrases = html.match(/const PHRASES = (\[[\s\S]*?\n\]);/)[1];
const { makeZip, encodeWav, normalize, PHRASES } = new Function(`${pure}; const PHRASES = ${phrases}; return { makeZip, encodeWav, normalize, PHRASES };`)();

const quiet = Float32Array.from([0.02, -0.04, 0.01]);
const peakOf = a => Math.max(...a.map(Math.abs));
if (Math.abs(peakOf(normalize(quiet, 0.04)) - 0.7) > 1e-6) throw new Error("normalize: тихое не подняли до 0.7");
const loud = Float32Array.from([0.9]);
if (normalize(loud, loud[0]) !== loud) throw new Error("normalize: громкое трогать нельзя");
if (peakOf(normalize(Float32Array.from([0.001]), 0.001)) > 0.0501) throw new Error("normalize: усиление больше 50×");

const sine = Float32Array.from({ length: 16000 }, (_, i) => 0.5 * Math.sin(2 * Math.PI * 440 * i / 16000));
const zip = makeZip([
  { name: "test/test_kk01.wav", data: encodeWav(sine, 16000) },
  { name: "test/manifest.jsonl", data: new TextEncoder().encode(JSON.stringify({ text: PHRASES[0][2] }) + "\n") },
]);
writeFileSync(process.argv[2], zip);

const ids = new Set(PHRASES.map(p => p[0]));
if (ids.size !== PHRASES.length) throw new Error("дубли id");
writeFileSync(new URL("./phrases.tsv", import.meta.url), "id\tcategory\ttext\n" + PHRASES.map(p => p.join("\t")).join("\n") + "\n");
const count = {}; PHRASES.forEach(p => count[p[1]] = (count[p[1]] || 0) + 1);
console.log("phrases:", PHRASES.length, count, "words long max:", Math.max(...PHRASES.filter(p => p[1].startsWith("long")).map(p => p[2].split(/\s+/).length)), "min:", Math.min(...PHRASES.filter(p => p[1].startsWith("long")).map(p => p[2].split(/\s+/).length)));
