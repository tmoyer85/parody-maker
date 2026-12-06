"""CPU-only stand-in for upstream RVC's tools.cuda_graph helpers.

Upstream wraps model calls in CUDA graphs on NVIDIA GPUs. This parody stack
is strictly CPU, so every helper simply calls the function directly.
"""


def run_cuda_graph(model, name, fn, *args):
    return fn(*args)


def cuda_graph_enabled(device=None):
    return False


def clear_cuda_graph_cache(model=None):
    return None


def configure_cuda_graph(*args, **kwargs):
    return None
