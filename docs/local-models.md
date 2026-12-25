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

## Memory and battery

Opening Assistant loads no weights. The first request starts a private worker and can take several seconds. Requests share one worker in the session and wait their turn. Switching models releases the previous one. Idle models unload after five minutes on AC power or one minute on battery, sooner under memory pressure. Battery Saver releases the worker after the request.

Use **Unload Now** in Settings or **Activity Monitor → Resources → Unload Model** to release an idle model immediately. **Remove** deletes the download. Neither action erases Assistant's conversation history.

The first load tries accessible Vulkan render devices in order of reported video memory, then the CPU if GPU startup fails. Use **Optimize** to compare a short sample on each available processor in turn. The test uses synthetic text, leaves no worker running and remembers the quickest successful completion for this model and hardware configuration. The result estimates response speed. It does not measure battery life, accuracy or the effect on other applications.

## Where data goes

Settings downloads pinned GGUF files from Hugging Face and verifies the byte count and SHA-256 before publishing them in `$XDG_DATA_HOME/lumenstep/models` (normally `~/.local/share/lumenstep/models`). The [catalog](../desktop/local_models.py) identifies each source and revision. See [Qwen 3](https://huggingface.co/Qwen/Qwen3-4B-GGUF) and [Gemma terms](https://ai.google.dev/gemma/terms).

The shell starts a Bubblewrap worker with a private network namespace, read-only weights, a temporary home and a private Unix socket. It has no desktop tools, session bus or access to the user's documents. Assistant supplies the text you send and keeps its usual local conversation history. A failed local request stays local. Start a new conversation to use an online agent.

**Other Model Services** connects to an existing Ollama, Gemma 3 snap or Qwen 3 snap on the standard loopback ports 11434, 8328 and 8338. Connect only to services you trust. They can forward prompts online and manage their own memory. Choose **Refresh** to update the list of models. Disconnecting leaves the service running.

## Extending the local runtime

The base `lumenstep-inference` package remains required for CPU fallback. Register a trusted discovery function in `ACCELERATORS` in [local_backends.py](../desktop/local_backends.py). The runtime reserves the ID `cpu` and appends the CPU after all accelerators. It receives the packaged runtime directory and model path. Yield a `Device` for each compatible processor, or none if the model or driver is unsupported. Each device points to a packaged `llama-server` directory and supplies device options, optional `GGML_` variables and a hardware and driver fingerprint. Use a stable ID independent of the display label.

`desktop/local_runtime.py` owns the sandbox, private socket, sequential calibration and worker lifetime. Each worker can access at most one render or accelerator node. The `_DRIVER_FILES` allowlist limits extra read-only driver mounts to `/sys`, `/usr/share/vulkan` and `/usr/share/libdrm`. A saved preference only selects a discovered ID. Changing the model, device mapping, driver fingerprint, kernel or runtime invalidates the result. Users who calibrated before this change can run **Optimize** again. See `desktop/test_local_runtime.py` for a test backend with a separate runtime package.

## Verification

Run `python3 -B desktop/test_local_backends.py`, `python3 -B desktop/test_local_models.py`, `python3 -B desktop/test_local_runtime.py` and `python3 -B desktop/test_runtime_isolation.py`. The runtime suite needs unprivileged user namespaces and Bubblewrap. Use `bash desktop/models-ui-test`, `bash desktop/assistant-test` and `bash activity/test.sh` for the native walkthroughs. These use disposable fixtures. For a hardware check use a disposable personal session, download a model, disconnect from the network, run Optimize, send two requests separated by an unload and check that GPU memory returns after unloading. Stop an active response and retry. Never use a real account as the test fixture.

With a trusted local package and an already downloaded copy of the exact catalog weights, run `nice -n 15 desktop/models-hardware-test build/packages/lumenstep-inference_*.deb qwen3-4b /path/to/Qwen3-4B-Q4_K_M.gguf`. Add `--all-devices` to exercise each discovered device individually and verify its stable device id before calibration. This unpacks the runtime and copies the model into a temporary profile. It runs calibration sequentially and exercises streaming through the Assistant driver, unloading from Activity Monitor's service, cancellation, restart and Battery Saver. The follow-up answer is printed for inspection.
