# Use Assistant on this computer

In a personal LumenStep session, open **System Settings → Actions & AI → On-Device Models**. Choose **Download** beside a text model. Qwen 3 · 4B uses about 2.5 GB of disk space. Choose the 0.6B version for a smaller download. Check the terms before downloading Gemma. Settings shows progress and can resume an interrupted transfer. Closing Settings leaves the job in Live Activities.

Press **Super+A**, open a new conversation, choose **On This Device** and check the model beside it. Try “Write a two-sentence invitation to a picnic.” After the download, these requests work offline. To use this provider for new conversations and writing tools, change **Default Assistant** in Settings. When several models are installed, **Default Local Model** picks one for new work. Older conversations keep their model.

The desktop recommends the **lumenstep-inference** package. If you installed without recommendations, install it with `sudo apt install lumenstep-inference` from the LumenStep APT archive. No language model comes with the package. Preview has no model setup.

## Try it across the desktop

* Select text in Editor, press **Super+/** and choose a writing action. Check the destination and review the result before replacing text.
* Use **Summarize in Assistant…** in Recorder or attach a text file or a short PDF to a conversation. Review the staged material before sending. For pictures use locally recognized text. These models accept text only.
* Type `/plan local Turn on dark mode` in the [Lumen console](console-natural-language.md). The model suggests steps. Review the plan before approving changes. A manually configured console model still takes precedence.
* In **Create My Widget**, ask for a small reminder that says “Take a walk”. Check the generated preview and any permissions. The regular widget validator still applies.

Keep requests short. The managed worker has room for 4,096 tokens including the model's chat format and answer. It uses recent completed exchanges, omits previous attachment bodies and drops older pairs when necessary. Attach the original again to ask about a detail. Select a shorter excerpt if the current request alone is too long. Check names, dates and amounts before using generated text.

## Choosing a model and processor

Before downloading, compare the disk size with the separate memory estimate. The estimate allows the size of the weights plus about 1 GiB for the runtime and context, as in the startup check. Actual residency depends on the processor and the request. **Recommended** is a starting point based on installed memory and available CPU threads. **Compatible** leaves room for a choice of model family or size. **Demanding** warns when memory headroom is small or the larger models may respond slowly. These are estimates. For a speed measurement on this computer, download a model and run **Optimize**.

**Local Model Performance** applies to the next managed request, including Assistant, writing tools, console plans and widget creation. You can undo it in Settings. The preference survives signing out and removing models. It leaves connected services and manually configured console runtimes alone.

| Setting | Processor choice |
| --- | --- |
| Automatic | On external power, start with the fastest tested processor. Avoid a busy GPU if the driver reports at least 80% use. On battery, favor the CPU. |
| Best Performance | Prefer the highest warm generation speed, even on battery or when graphics are busy. Compare warm completion times if token counts are missing. |
| Balanced | Avoid busy GPUs. Among processors within 25% of the fastest test time, prefer lower video memory use. Start with CPU before testing. |
| Best Battery Life | Favor the CPU to avoid waking an accelerator. This is a precaution, with no guarantee of longer battery life. |
| Keep GPU Free | Use only the CPU for ordinary requests. Running **Optimize** explicitly still tests the available accelerators. |

Battery Saver favors CPU in every mode. When available RAM runs low, speed-oriented choices give priority to lower measured worker RAM. Missing graphics load readings leave the normal order in place. Before testing, the default on external power tries accessible Vulkan devices in order of reported video memory, then CPU. A failed startup can fall back to another eligible local processor. The selection is reconsidered between requests. A change never moves a running answer or replays already streamed text.

## Memory and battery

Opening Assistant loads no weights. The first request starts a private worker and can take several seconds. Requests share one worker in the session and wait their turn. Switching models releases the previous one. Idle models unload after five minutes on AC power or one minute on battery, sooner under memory pressure. Battery Saver releases the worker after the request.

Use **Unload Now** in Settings or **Activity Monitor → Resources → Unload Model** to release an idle model immediately. **Remove** deletes the download. Neither action erases Assistant's conversation history.

Activity Monitor shows the processor actually in use, recent completed requests on this worker and the time since its last answer. Speed uses reported generation timings or the service's token count divided by elapsed request time. Without token accounting it is unavailable. RAM is sampled resident memory across the isolated worker processes and can count shared pages more than once. VRAM comes from per-client graphics driver accounting where available. Shared graphics memory may overlap with RAM. These samples can miss peaks. Paused samples and exports omit the model.

## What Optimize measures

The test starts each processor separately and asks it to count twice, without using any conversation. Startup includes loading or compiling the model. Cold time to first token includes startup up to the first visible text. Warm time starts with the second request on the same worker. Speed is from the warm request. For the short exchange used by Automatic, the test adds startup, the first completion and twice the second completion time to approximate a short exchange. The test leaves no worker running. Its result estimates performance on short requests and does not assess answer quality.

Package energy covers startup and both requests when Linux exposes readable, comparable CPU package counters. It includes other work, can miss discrete graphics and cannot establish whole-computer efficiency. Missing, restricted or ambiguous readings are unavailable. The desktop never asks for extra access or changes permissions to obtain them.

Only processor IDs and numerical results are saved under `$XDG_CACHE_HOME/lumenstep/inference` (normally `~/.cache/lumenstep/inference`). A changed model, processor inventory, driver fingerprint, kernel, CPU allocation or runtime can invalidate the comparison. Run **Optimize** again after an upgrade. A canceled test leaves the previous completed comparison intact. Old single-processor results are ignored. Experimental NPUs are eligible only after winning the current model’s comparison.

## Intel NPU (experimental)

On an amd64 PC with a working Intel NPU, install the matching `lumenstep-inference-openvino` package alongside `lumenstep-inference`. From an amd64 build or release bundle, run `sudo apt install ./lumenstep-inference_*.deb ./lumenstep-inference-openvino_*.deb` in the package directory. Other PCs need only the standard package. The add-on reuses the existing model files.

In **System Settings → Actions & AI**, choose **Optimize** for an installed Qwen 3 model or Gemma 3 · 4B. Gemma 3 · 1B stays on CPU or Vulkan. The NPU trial can take several minutes to compile the model. Stop the job in Activities if needed. If the NPU wins, the result names **Intel NPU · OpenVINO**. Check Activity Monitor to see when it is actually used. LumenStep keeps no persistent compiled model cache.

An ordinary request tries the NPU only after it wins **Optimize** for that model. If startup fails, the worker tries Vulkan and CPU locally. Run **Optimize** again after changes to the drivers, model or runtime. Idle unloading, cancellation and Battery Saver apply to all processors.

If the NPU is skipped, check that the kernel's `intel_vpu` driver and firmware are working, your account has read and write access to its `/dev/accel/accelN` node, and Intel's Level Zero NPU driver and compiler are installed in `/usr/lib/x86_64-linux-gnu`. The package depends on Debian's Level Zero loader. It does not install vendor drivers or change device permissions. Consult the [Intel Linux NPU driver guide](https://github.com/intel/linux-npu-driver/blob/main/docs/overview.md) for hardware requirements and the [llama.cpp OpenVINO notes](https://github.com/ggml-org/llama.cpp/blob/v1.2.0/docs/backend/OPENVINO.md) for limitations. Physical NPU inference on Debian 13 still needs validation.

## AMD Ryzen AI (experimental)

This add-on targets XDNA 2 on amd64 PCs with AVX-512F. Settings checks for PCI device `1022:17f0`, the `amdxdna` driver and read/write access to its `/dev/accel/accelN` node. First-generation XDNA and systems with only Radeon graphics use the normal Vulkan and CPU paths. Physical NPU inference on Debian 13 still needs validation.

Check the [FastFlowLM Linux requirements](https://fastflowlm.com/docs/install_lin/) for kernel, firmware and locked memory limits before installing. Stock Debian 13's 6.12 kernel alone is insufficient. FastFlowLM calls for Linux 7 or later or a compatible backported driver and NPU firmware 1.1 or later. The add-on bundles XRT. It leaves the kernel, firmware, permissions and system limits alone.

1. In a matching amd64 package directory, run `sudo apt install ./lumenstep-inference_*.deb ./lumenstep-inference-ryzen_*.deb`.
2. Download **Qwen 3** in **System Settings → Actions & AI → On-Device Models**. Keep this original GGUF for local fallback. Gemma stays on the standard runtime on these PCs.
3. Under **Ryzen AI Acceleration**, download the extra files for the same model. Allow an additional 0.70 GB for 0.6B, 1.71 GB for 1.7B or 3.30 GB for 4B. The [pinned files](../desktop/local_ryzen.py) come from FastFlowLM on Hugging Face. The NPU uses a different quantization, so answers may differ. **Remove** in this section deletes only the extra files. You can remove them even after removing the original model or the add-on.
4. Choose **Optimize** beside the original model. This compares cold and warm requests on the available processors. If Ryzen AI wins, Activity Monitor shows **Ryzen AI · NPU** while it runs. Run **Optimize** again after changing the files, runtime or drivers.

Keep choosing **On This Device** and the original model in Assistant. The worker verifies all four extra files before launch and checks the loaded model and processor before sending text. FastFlowLM's loopback server runs inside the worker's private network namespace. It opens no port on the host and exits with the worker on cancellation or unload. Startup failures fall back to Vulkan or CPU locally. Requests that need a grammar, including console plans, use llama.cpp.

## Where data goes

Settings downloads pinned GGUF files from Hugging Face and verifies the byte count and SHA-256 before publishing them in `$XDG_DATA_HOME/lumenstep/models` (normally `~/.local/share/lumenstep/models`). The [catalog](../desktop/local_models.py) identifies each source and revision. See [Qwen 3](https://huggingface.co/Qwen/Qwen3-4B-GGUF) and [Gemma terms](https://ai.google.dev/gemma/terms).

The shell starts a Bubblewrap worker with a private network namespace, read-only weights, a temporary home and a private Unix socket. It has no desktop tools, session bus or access to the user's documents. Assistant supplies the text you send and keeps its usual local conversation history. A failed local request stays local. Start a new conversation to use an online agent.

**Other Model Services** connects to an existing Ollama, Gemma 3 snap or Qwen 3 snap on the standard loopback ports 11434, 8328 and 8338. Connect only to services you trust. They can forward prompts online and manage their own memory. Choose **Refresh** to update the list of models. Disconnecting leaves the service running.

## Extending the local runtime

The base `lumenstep-inference` package remains required for CPU fallback. Register a trusted discovery function in `ACCELERATORS` in [local_backends.py](../desktop/local_backends.py). The runtime reserves the ID `cpu` and appends the CPU after all accelerators. It receives the packaged runtime directory and model path. Yield a `Device` for each compatible processor, or none if the model or driver is unsupported. Each device identifies a packaged runtime and supplies a hardware and driver fingerprint. A `llama-server` device can supply a read-only ggml plug-in, device options and `GGML_` variables. [FastFlowLM](../desktop/local_ryzen.py) uses a dedicated launch path and a private socket relay. Use a stable ID independent of the display label.

`desktop/local_runtime.py` owns the sandbox, private socket, sequential calibration and worker lifetime. Each worker can access at most one render or accelerator node. The `_DRIVER_FILES` allowlist limits extra read-only driver mounts to `/sys`, `/usr/share/vulkan` and `/usr/share/libdrm`. A saved preference only selects a discovered ID. Changing the model, device mapping, driver fingerprint, kernel or runtime invalidates the result. Users who calibrated before this change can run **Optimize** again. See `desktop/test_local_runtime.py` for a test backend with a separate runtime package.

## Verification

Run `python3 -B desktop/test_local_policy.py`, `python3 -B desktop/test_local_metrics.py`, `python3 -B desktop/test_local_backends.py`, `python3 -B desktop/test_local_models.py`, `python3 -B desktop/test_local_runtime.py` and `python3 -B desktop/test_runtime_isolation.py`. The runtime suite needs unprivileged user namespaces and Bubblewrap. Use `bash desktop/models-ui-test`, `bash desktop/assistant-test` and `bash activity/test.sh` for the native walkthroughs. These use disposable fixtures. For a hardware check use a disposable personal session, download a model, disconnect from the network, run Optimize, send two requests separated by an unload and check that GPU memory returns after unloading. Stop an active response and retry. Never use a real account as the test fixture.

With a trusted local package and an already downloaded copy of the exact catalog weights, run `nice -n 15 desktop/models-hardware-test build/packages/lumenstep-inference_*.deb qwen3-4b /path/to/Qwen3-4B-Q4_K_M.gguf`. Add `--all-devices` to exercise each discovered device individually and verify its stable device id after calibration. This unpacks the runtime and copies the model into a temporary profile. It runs calibration sequentially and exercises streaming through the Assistant driver, unloading from Activity Monitor's service, cancellation, restart and Battery Saver. The follow-up answer is printed for inspection.

On a Ryzen AI machine, place the four matching `ryzen-<model-id>-*` files from the disposable download directory beside the GGUF. Run, for example, `nice -n 15 desktop/models-hardware-test build/packages/lumenstep-inference_*.deb qwen3-0.6b /path/to/qwen3-0.6b.gguf --ryzen-package build/packages/lumenstep-inference-ryzen_*.deb`. The test requires a response from the selected NPU and fails if another processor answered in its place. Check Activity Monitor, idle unload and cancellation on that machine as well.

On an Intel NPU machine, also pass `--openvino-package build/packages/lumenstep-inference-openvino_*.deb`. This requires a discovered NPU and a successful response from every processor, even if a different one wins calibration. Check that Activity Monitor reports the same device and that cancellation during compilation leaves no worker running.
