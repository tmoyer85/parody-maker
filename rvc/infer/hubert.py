"""Fairseq-free HuBERT loader for RVC (CPU).

Loads the original fairseq ``hubert_base.pt`` checkpoint (as shipped by the
RVC project) into torchaudio's HuBERT-Base implementation, so neither fairseq
nor transformers is required. Exposes the same ``extract_hubert_features``
API that upstream ``infer/vc/pipeline.py`` imports.

  * RVC v1 models: output of encoder layer 9 -> final_proj (256-D)
  * RVC v2 models: output of encoder layer 12 (768-D)
"""

import logging
import pickle
import types

import torch
from torch import nn
from torchaudio.models import hubert_base
from torchaudio.models.wav2vec2.utils.import_fairseq import _convert_state_dict

logger = logging.getLogger(__name__)


class _Stub:
    """Placeholder for classes (fairseq/omegaconf config objects) we don't need."""

    def __init__(self, *args, **kwargs):
        pass

    def __setstate__(self, state):
        pass

    def __call__(self, *args, **kwargs):
        return _Stub()


class _LenientUnpickler(pickle.Unpickler):
    def find_class(self, module, name):
        try:
            return super().find_class(module, name)
        except (ImportError, AttributeError):
            return _Stub


_lenient_pickle = types.ModuleType("lenient_pickle")
_lenient_pickle.Unpickler = _LenientUnpickler
_lenient_pickle.load = lambda f, **kw: _LenientUnpickler(f, **kw).load()
_lenient_pickle.__name__ = "lenient_pickle"


class HubertRVC(nn.Module):
    def __init__(self):
        super().__init__()
        self.hubert = hubert_base()
        self.final_proj = nn.Linear(768, 256)


def load_hubert(path, device="cpu"):
    ckpt = torch.load(
        path, map_location="cpu", pickle_module=_lenient_pickle, weights_only=False
    )
    sd = ckpt["model"] if isinstance(ckpt, dict) and "model" in ckpt else ckpt
    proj = {k.split(".", 1)[1]: v for k, v in sd.items() if k.startswith("final_proj.")}
    body = {
        k: v
        for k, v in sd.items()
        if not k.startswith(("final_proj.", "label_embs_concat", "mask_emb"))
    }
    converted = _convert_state_dict(body)

    model = HubertRVC()
    target_keys = set(model.hubert.state_dict().keys())
    # torch>=2.1 weight_norm via parametrizations uses different key names.
    remap = {
        "encoder.transformer.pos_conv_embed.conv.weight_g": "encoder.transformer.pos_conv_embed.conv.parametrizations.weight.original0",
        "encoder.transformer.pos_conv_embed.conv.weight_v": "encoder.transformer.pos_conv_embed.conv.parametrizations.weight.original1",
    }
    for old, new in remap.items():
        if old in converted and old not in target_keys and new in target_keys:
            converted[new] = converted.pop(old)
    missing, unexpected = model.hubert.load_state_dict(converted, strict=False)
    if missing or unexpected:
        raise RuntimeError(
            f"HuBERT weight mismatch. missing={missing} unexpected={unexpected}"
        )
    model.final_proj.load_state_dict(proj)
    return model.eval().to(device)


def extract_hubert_features(model, source, version, padding_mask=None):
    if version not in {"v1", "v2"}:
        raise ValueError(f"Unsupported RVC feature version: {version!r}")
    num_layers = 9 if version == "v1" else 12
    feats, _ = model.hubert.extract_features(source.float(), num_layers=num_layers)
    out = feats[-1]
    if version == "v1":
        out = model.final_proj(out)
    return out
