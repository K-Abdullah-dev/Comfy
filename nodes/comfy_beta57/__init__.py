"""Register the 'beta57' scheduler globally so every KSampler / KSamplerAdvanced can pick it.

beta57 = ComfyUI's built-in beta scheduler with alpha=0.5, beta=0.7. This is the exact
definition RES4LYF uses (its __init__.py) and the same curve as HaDeS's 'anima_beta57'
(which only exists inside HaDeS's own sampler nodes). Shipped from the Comfy repo by
setup_anima.sh instead of installing all of RES4LYF. Adds no nodes and needs no packages.
If RES4LYF is ever installed too, whichever loads first registers it; the other skips.
"""
from functools import partial

import comfy.samplers
from comfy.samplers import SCHEDULER_HANDLERS, SCHEDULER_NAMES, SchedulerHandler

if "beta57" not in SCHEDULER_HANDLERS:
    SCHEDULER_HANDLERS["beta57"] = SchedulerHandler(
        handler=partial(comfy.samplers.beta_scheduler, alpha=0.5, beta=0.7), use_ms=True
    )
if "beta57" not in SCHEDULER_NAMES:
    # KSampler.SCHEDULERS is this same list object, so the dropdowns pick it up.
    SCHEDULER_NAMES.append("beta57")

NODE_CLASS_MAPPINGS = {}
NODE_DISPLAY_NAME_MAPPINGS = {}
