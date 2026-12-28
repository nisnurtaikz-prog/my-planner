"""Build the bundled Kazakh-only Whisper model (ISSAI KSC2 training data).

Run with the dependencies in tool/requirements-kazakh-asr.txt. Downloads are
pinned; generated weights stay in ignored build/kk-asr/mobile, not in Git.
"""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import sys
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
WORK = ROOT / "build/kk-asr"
REV = "2f0727ca8a577b1a0d463114511ff6602fb703b6"
SHERPA_REV = "cd2b345542767c6652b01d61a37c2ac4dca1dfc9"


def main():
    import torch
    from huggingface_hub import hf_hub_download
    from safetensors.torch import load_file
    from whisper.model import ModelDimensions, Whisper, disable_sdpa

    WORK.mkdir(parents=True, exist_ok=True)
    os.chdir(WORK)
    weights = hf_hub_download("akuzdeuov/whisper-base.kk", "model.safetensors", revision=REV)
    assert hashlib.sha256(Path(weights).read_bytes()).hexdigest() == "a5c9f3c293e98dddac686026ec698f1021e7c9bd813717a2408ff7f03c885a5a"
    cfg = json.loads(Path(hf_hub_download("akuzdeuov/whisper-base.kk", "config.json", revision=REV)).read_text())
    dims = ModelDimensions(n_mels=cfg["num_mel_bins"], n_audio_ctx=cfg["max_source_positions"],
        n_audio_state=cfg["d_model"], n_audio_head=cfg["encoder_attention_heads"], n_audio_layer=cfg["encoder_layers"],
        n_vocab=cfg["vocab_size"], n_text_ctx=cfg["max_target_positions"], n_text_state=cfg["d_model"],
        n_text_head=cfg["decoder_attention_heads"], n_text_layer=cfg["decoder_layers"])
    replacements = {
        "layers.": "blocks.", "self_attn.k_proj": "attn.key", "self_attn.q_proj": "attn.query",
        "self_attn.v_proj": "attn.value", "self_attn.out_proj": "attn.out", "self_attn_layer_norm": "attn_ln",
        "encoder_attn.k_proj": "cross_attn.key", "encoder_attn.q_proj": "cross_attn.query",
        "encoder_attn.v_proj": "cross_attn.value", "encoder_attn.out_proj": "cross_attn.out",
        "encoder_attn_layer_norm": "cross_attn_ln", "fc1": "mlp.0", "fc2": "mlp.2",
        "final_layer_norm": "mlp_ln", "encoder.layer_norm": "encoder.ln_post",
        "decoder.layer_norm": "decoder.ln", "embed_positions.weight": "positional_embedding",
        "embed_tokens": "token_embedding",
    }
    state = {}
    for key, value in load_file(weights).items():
        if key == "proj_out.weight":
            continue
        key = key.removeprefix("model.")
        for old, new in replacements.items():
            key = key.replace(old, new)
        state[key] = value
    model = Whisper(dims)
    model.load_state_dict(state, strict=True)
    if '--test-audio' in sys.argv:
        import numpy as np
        import soundfile as sf
        import whisper
        torch.set_num_threads(2)
        for f in sorted((WORK / 'test_audio').glob('*.wav')):
            samples, rate = sf.read(str(f), dtype='float32')
            assert rate == 16000
            mel = whisper.log_mel_spectrogram(whisper.pad_or_trim(samples))
            result = whisper.decode(model, mel, whisper.DecodingOptions(language='kk', fp16=False, beam_size=5))
            print(f.name, result.text, flush=True)
        return
    exporter = WORK / "export-pinned.py"
    urllib.request.urlretrieve(f"https://raw.githubusercontent.com/k2-fsa/sherpa-onnx/{SHERPA_REV}/scripts/whisper/export-onnx.py", exporter)
    spec = importlib.util.spec_from_file_location("exporter", exporter)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    module.load_model = lambda _: model
    sys.argv = [str(exporter), "--model", "base"]
    torch.set_num_threads(2)
    with disable_sdpa():
        module.main()
    publish()


# Whisper (OpenAI/HF) never lets the first sampled token be end-of-text or a blank
# (begin_suppress_tokens); sherpa-onnx's greedy decoder does. This fine-tune then
# often ends at step 0 and a clear phrase becomes "". sherpa calls the decoder with
# offset == 0 only for the initial prompt, so the bias is applied exactly there.
def suppress_initial_eot(src, dst, eot=50257, blank=220):
    import numpy as np
    import onnx
    from onnx import helper, numpy_helper
    m = onnx.load(str(src))
    g = m.graph
    producer = next(n for n in g.node if "logits" in n.output)
    producer.output[list(producer.output).index("logits")] = "logits_raw"
    mask = np.zeros(g.output[0].type.tensor_type.shape.dim[2].dim_value, np.float32)
    mask[[eot, blank]] = -1e9
    g.initializer.extend([numpy_helper.from_array(np.array([0], np.int64), "sup_zero"),
                          numpy_helper.from_array(mask, "sup_mask")])
    g.node.extend([
        helper.make_node("Equal", ["offset", "sup_zero"], ["sup_first"]),
        helper.make_node("Cast", ["sup_first"], ["sup_first_f"], to=onnx.TensorProto.FLOAT),
        helper.make_node("Mul", ["sup_first_f", "sup_mask"], ["sup_bias"]),
        helper.make_node("Add", ["logits_raw", "sup_bias"], ["logits"]),
    ])
    onnx.checker.check_model(m)
    onnx.save(m, str(dst))


def publish():
    out = WORK / "mobile"
    out.mkdir(exist_ok=True)
    for src, dst in [("base-encoder.int8.onnx", "encoder.int8.onnx"), ("base-tokens.txt", "tokens.txt")]:
        shutil.copyfile(WORK / src, out / dst)
    suppress_initial_eot(WORK / "base-decoder.int8.onnx", out / "decoder.int8.onnx")
    # Silero VAD (v4, as packaged by sherpa-onnx) for endpointing and trimming in kazakh_asr.dart.
    vad = out / "silero_vad.onnx"
    urllib.request.urlretrieve("https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.onnx", vad)
    assert hashlib.sha256(vad.read_bytes()).hexdigest() == "9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6"
    manifest = {f.name: {"bytes": f.stat().st_size, "sha256": hashlib.sha256(f.read_bytes()).hexdigest()}
                for f in out.iterdir() if f.suffix in (".onnx", ".txt")}
    (out / "manifest.json").write_text(json.dumps(manifest, indent=2))
    print(json.dumps(manifest, indent=2))


if __name__ == "__main__":
    # --publish: re-run only the post-export step on an existing export
    publish() if "--publish" in sys.argv else main()
