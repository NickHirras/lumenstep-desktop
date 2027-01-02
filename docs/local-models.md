# Use Assistant on this computer

Assistant works with the AI subscription you already have, through its official command-line agent, or with a model that runs entirely **On This Device**. This page covers the second kind. You can use both, in separate conversations.

In a personal LumenStep session, open **System Settings → Actions & AI → Local AI** (or search **On-Device Models**). The page separates **Installed** models from **Starter Models** (folding extra curated options under **More starter models**), lets you queue multiple downloads, and adds **Browse Hugging Face…** and **Import GGUF File…** for any conversational GGUF architecture supported by the installed runtime:

| Starter model | Download | Terms |
| --- | --- | --- |
| Qwen 3 · 0.6B | 0.6 GB | Apache 2.0 |
| Qwen 3 · 1.7B | 1.8 GB | Apache 2.0 |
| Qwen 3 · 4B | 2.5 GB | Apache 2.0 |
| Gemma 3 · 1B | 0.8 GB | [Gemma terms](https://ai.google.dev/gemma/terms) |
| Gemma 3 · 4B | 2.5 GB | [Gemma terms](https://ai.google.dev/gemma/terms) |
| [Gemma 4 · 12B](https://huggingface.co/ggml-org/gemma-4-12B-it-GGUF) | 7.4 GB including the image projector | Apache 2.0 |
| [Gemma 4 · 26B A4B](https://huggingface.co/ggml-org/gemma-4-26B-A4B-it-GGUF) | 15.4 GB including the image projector | Apache 2.0 |
| [SmolVLM · 500M (vision)](https://huggingface.co/ggml-org/SmolVLM-500M-Instruct-GGUF) | 0.55 GB including the image projector | Apache 2.0 |

A smaller model downloads faster and uses less memory. A larger one usually gives better answers. **Gemma 4 · 26B A4B** is for computers with 32 GB of memory. It reads only about 4B of its weights for each word, so where memory is fast it answers nearly as quickly as a 4B model. Settings estimates memory and speed from each GGUF header (including MoE active weights and KV-cache cost) and [recommends the 26B](#when-the-26b-is-recommended) only on a computer that shows it can keep up. New downloads test available processors automatically on multi-processor machines or models over 5 GB; **Open in Assistant** becomes the primary button once measured, with raw per-processor timings tucked under **Processor details**. Context windows scale automatically with installed memory up to 64K tokens on high-RAM systems.

**Browse Hugging Face…** searches conversational GGUF repositories compatible with the installed `llama.cpp` architecture list (or resolves a pasted `owner/repo` / `https://huggingface.co/...` link directly), filters by **Fits This Computer**, **Vision**, **Tools**, or **All Compatible**, groups quantizations (and multi-part split shards plus `mmproj` vision projectors) behind a single **Quantization** menu, pins exact commit SHAs and LFS SHA-256 digests, and probes the first 16 KiB of the GGUF header before download to estimate memory, predicted speed, and context length. **Import GGUF File…** validates and copies a local `.gguf` file (plus unambiguous matching shards or `mmproj` projector in the same folder) into `$XDG_DATA_HOME/lumenstep/models` with mode `0600`. Custom and imported models are recorded in `custom.json` and run inside the same offline Bubblewrap sandbox.

Each result groups the model, repository, license and capabilities with its variants. **Fits This Computer** includes a result if any variant fits. Choose **Quantization** to compare variants in place. The button shows the download size. The context limit and estimated memory describe running the selected variant. A larger variant can exceed available memory even when another variant fits.

Press **Super+A**, open a new conversation, choose **On This Device** and check the model beside it. Try “Write a two-sentence invitation to a picnic.” After the download, these requests work offline. To use this provider for new conversations and writing tools, change **Default Assistant** in Settings. When several models are installed, **Default Local Model** picks one for new work. Older conversations keep their model.

The desktop recommends the **lumenstep-inference** package. If it is missing, the page shows **Open in Store** in place of the downloads. Install it there, or run `sudo apt install lumenstep-inference`. The downloads appear as soon as it is installed. No language model comes with the package. Preview has no model setup.

## Automatic chat titles

Assistant starts naming a new chat as soon as you send the first message. You can keep working while the name replaces the opening words in the sidebar. A group you create gets its name from the titles of its open chats. If those names are still being generated, Assistant picks a shared topic locally and refines it once the names arrive. Neither step waits for the agents to finish their work. Right-click a chat or group and choose **Rename** to keep your own name. Clear a group name to switch back to automatic naming. Project headings always use the folder name.

Assistant asks the same provider in a separate background request. It prefers a lightweight model from that provider’s available models and the lowest supported thinking level. If it can’t identify a lighter model, it can reuse the one that answered you. Your conversation keeps its own model, level and history. No on-device model or extra download is required.

For an online agent, naming can use a little more of your plan even if you later stop the main request. Assistant sends up to the first 800 characters of the opening message or an attachment label. For a group it sends up to 12 open chat names, which can include names you chose yourself. It leaves out file contents, drafts and replies.

If chats use different providers, the original provider can’t be verified, or the request fails or takes too long, Assistant picks key phrases on your computer. Chats started from a reviewed Console prompt also use local key phrases. Local Only blocks online naming. On-device naming also respects power and background activity limits.

## On-Device Assistance

In a personal session open **System Settings → Actions & AI → Actions** and turn on **On-device assistance**. The first switch clears the existing on-demand keyword cache and pre-enables the six standard local sources (**Notes and PDFs in Documents**, **Recorder transcripts**, **Saved Reader articles**, **Calendar events**, **Contacts** and **Mail and drafts**), leaving **Shared notes in Notes**, background updates, notification summaries and local writing or transcript tools off until chosen. Use **Turn All On** or **Turn All Off** beside **Recall Sources** to change every source at once, then adjust individual sources. If you leave **On-device assistance** untouched, regular keyword Recall continues to work on demand.

* **Find a document by topic.** With **Notes and PDFs in Documents** on, write “Hotel and airline tickets for Coimbra.” in a sample note. Press **Super** and type “find my notes about a vacation in Coimbra”. The launcher can find the note even though “vacation” never appears in it. **Super+/** searches the same index. Return opens the original. A hint such as **Consider Documents/Travel** is a suggestion only. To move a file, inspect it and choose the destination in Files.
* **Find a shared note in Actions.** Enable **Shared notes in Notes**. Press **Super+/** and type a phrase from a note you have shared with agents in Notes. Return opens the matching canvas. Actions asks Notes directly for each search and checks sharing again when you open the result. Recall keeps no copy of the canvas or its title. This switch leaves the launcher and Desktop MCP search unchanged.
* **Find a passage.** With **Recorder transcripts** on, try “find the recording about the turbine”. Recall uses existing transcripts. It never activates a microphone or transcribes files in the background.
* **Catch up.** Enable **Summarize visible notifications** under **Launcher & Notifications** and open **Super+N**. With two or more eligible items, the drawer groups counts by app and highlights up to three distinct subjects, starting with urgent ones. It omits bodies, sensitive, temporary and snoozed entries. Filtering hides the summary. A Focus or Quiet digest takes precedence.
* **Review text.** Download a model and enable **On-Device Writing & Transcripts** (or expand it to choose **Suggest writing improvements** or **Summarize meeting transcripts** individually) under **Selection Services (Super+/)**. Select a paragraph or transcript in Editor and press **Super+/**. Choose the corresponding action and review the selection and model before **Generate**. Compare the proposal to the source, especially names, deadlines and decisions. Cancel leaves the original alone. These two actions always use a verified model on this device, even with a subscription set as the default. Other writing actions retain their own destination.
* **Work from audio.** In a new **On This Device** conversation attach a [short WAV](#documents-and-speech) after setting up local speech recognition. With meeting help enabled, the transcript offers starter questions about decisions, assignments and open questions. Choosing one prepares an editable draft. Check the transcript and prompt before **Send**. For a longer meeting, export the transcript from Recorder and select passages in Editor.

Topic search uses a small English vocabulary of related terms for travel, work, finance, health, home, learning, projects, events and family. It combines those terms with keyword matching and source filters. It scans up to 16,000 characters per indexed passage for topics and skips uncertain filing suggestions. Results can miss a synonym or match a related item. No query goes to a model. Desktop MCP retains its existing keyword, folder and permission limits.

**Privacy and cleanup.** The index holds plain text and topic labels in the owner-only `$XDG_STATE_HOME/lumenstep/recall.sqlite3` cache. Documents come from `~/Documents` and `~/LumenStep/Documents`. Mail and Contacts use local mailboxes, drafts and address books. Scoped indexing skips the shared Online Accounts cache because its source identifiers do not distinguish services offline. Add excluded folders in **System Settings → Privacy**. Changing indexed sources or exclusions clears the cache, which can make the next search incomplete while it rebuilds. **Pause** / **Resume** beside **Clear Recall Index…** keeps the cache and stops or resumes use. **Clear Recall Index…** removes cached content and pauses assistance. Turning assistance off clears the cache, forgets source choices and stops Recall until you enable it again. Clearing the index leaves originals, conversations, downloaded models and notification history alone.

**Update index in the background** allows short, low-priority passes on AC power while unlocked. Updates wait during capture, sharing, Battery Saver, Best Battery Life, low memory or a busy model runtime. A complete pass repeats after five minutes. Searches can still request foreground updates. The desktop stores switches and pending cleanup in a private `ambient.json` file beside the index and retries unfinished cleanup after restart.

To exercise both selection actions with sample text, a packaged runtime and an already downloaded model, run `desktop/models-hardware-test build/packages/lumenstep-inference_*.deb qwen3-0.6b /path/to/qwen3-0.6b.gguf --assistance`. It uses a disposable home and prints the selected processor and proposed text. Read the output for accuracy.

## Try it across the desktop

* Select text in Editor, press **Super+/** and choose a writing action. Check the destination and review the result before replacing text.
* Press **Ctrl+Shift+S** in Mail or Reader to [summarize what you are reading](#summarize-in-mail-and-reader).
* Use **Summarize in Assistant…** in Recorder, or attach a text file, PDF or picture to a conversation. Review the staged material before sending.
* Attach a project with **+ Folder** and ask for a change. Read the `+N / −M` card below the reply before you keep it.
* Type `/plan local Turn on dark mode` in the [Lumen console](console-natural-language.md). The model suggests steps. Review the plan before approving changes. A manually configured console model still takes precedence.
* In **Create My Widget**, ask for a small reminder that says “Take a walk”. Check the generated preview and any permissions. The regular widget validator still applies.

Check names, dates and amounts before using generated text.

## Desktop tools and folders

A conversation with **Qwen 3**, **Gemma 3** or **Gemma 4** on this device can read open windows, search your notes, open a cited page, stage a draft and edit files in the folders you attach. It uses the same [Desktop MCP](hig/assistant.md#desktop-mcp-lumen-mcp-consequence-tiers) tools as a subscription agent, always in **Safe Mode**.

The model itself never touches the desktop. It stays inside its sandbox and can only reply with text or ask for a tool by name. Assistant, running outside the sandbox, checks each request and carries it out over the conversation's authenticated `$XDG_RUNTIME_DIR/lumen-mcp.sock`. The sandbox gains no folder, socket or network access. The protections you already know apply:

* Tools reach only the folders attached to that conversation. `~/.ssh`, `~/.gnupg` and keyrings stay blocked, even when Home is attached.
* Saving a record, writing a file or changing a setting asks first, with **Allow Once**, **Allow in Thread** and **Deny**.
* A turn that changes files shows a `+N / −M` card with each diff and **Revert Turn Changes…**.
* A finished tool leaves a button such as **Show in Editor** or **Open p. 14 in Preview**.
* Locking the screen stops every tool call.

To leave room for your question, Assistant offers the model at most 12 tools that suit the request, in fewer than 650 tokens. If the model misses one, name the app: “Search my **Calendar** for the dentist.” **Full Access** is not available, and External MCP Servers attach only to subscription agents.

## Pictures

Drop a picture on the conversation, paste one with **Ctrl+V**, attach it with **Ctrl+O**, or choose one in Camera or Screen Inspect. Open its chip to check the picture and any accompanying text. Use the separate **×** to remove it. Check the selected model before sending.

* **SmolVLM** sees the pixels. Try “What color is the circle?” or “Where is the toolbar?” with a picture you know. Send one still PNG, JPEG or WebP per message, up to 16 MiB and 64 megapixels. Assistant strips metadata, places transparent areas on white and fits the picture within 1,024 × 1,024 pixels. The reply says **Vision · On this device**. Attach the picture again for another look. This small model can miss details and misread labels. It has no desktop tools or folder access.
* **Gemma 4** sees pictures the same way and reads labels better. It also has desktop tools and folders, but not in a message with a picture. Ask about the picture first, then continue in the same conversation.
* **Qwen 3 and Gemma 3** receive text. On **Send**, Assistant uses existing recognized text or runs Tesseract and ZBar locally to read words and codes. Look for **Recognized text · On this device**. If nothing is readable, add a question or choose a different picture.
* **Screen Inspect** can supply both a screenshot and recognized text. Choose **Use Recognized Text** in the preview to discard the picture and keep the text for review. This leaves the message unsent. For a scanned page, use text recognition in Preview and send the result to Assistant.

SmolVLM and Gemma 4 appear after Settings verifies both the model and its matching projector, which converts pixels to model input. **Resume** continues an interrupted download. **Optimize** tests disposable colored shapes on available processors. The two files share one download, memory estimate and removal action.

## Documents and speech

Use **Ctrl+O** to attach text or code up to 128 KiB or a PDF up to 64 MiB. Assistant extracts text from the first 15 PDF pages, up to 64 KiB. Open the chip to review an excerpt. Check the original for tables, images and any pages outside that range.

For a voice memo, set up local speech recognition in **System Settings → Input Devices → Dictation**. Choose **On This Device** and attach a WAV file up to two minutes and 24 MiB. Use 16-bit PCM with one or two channels at 16, 44.1 or 48 kHz. Assistant transcribes the selected file locally without opening the microphone. **Escape** cancels transcription. Review the transcript chip, then send a question or remove the chip. Only transcript text reaches the language model.

For longer recordings, use **Summarize in Assistant…** in Recorder or send an existing transcript from Listen. To dictate a new prompt, press **Ctrl+Shift+D** to start and again to stop. Review the words in the composer before sending.

## Long documents and transcripts

The managed worker has room for 4,096 tokens, roughly 3,000 words, including the model's chat format and answer. Three models get more when the computer would still have 6 GiB of memory beside them:

| Model | Computer with 16 GB | Computer with 32 GB |
| --- | --- | --- |
| Qwen 3 · 4B | 16,384 tokens | 16,384 tokens |
| Gemma 4 · 12B | 8,192 tokens | 8,192 tokens |
| Gemma 4 · 26B A4B | Too large | 16,384 tokens |

The size follows installed memory, so it does not change while other apps come and go. A model that can use an NPU on this computer stays at 4,096. With more room, conversations keep more history, tools return longer results, and App Builder and the summaries in Mail and Reader read more at once. Reading a full window can take a minute or more before the answer starts. The next message in the same conversation reads only what is new where it can. Other Model Services are always sent 4,096 tokens or fewer.

Assistant fits longer material in one of two ways:

* **Ask something specific.** For “What did we decide about the launch date?”, Assistant ranks the passages by your words (BM25) and sends the best ones that fit. The turn says **Selected 6 of 48 passages · On this device**. Page and time marks such as `[Page 14]` and `[12:30]` stay with each passage, so you can check the source.
* **Ask for the whole thing.** `/summarize-doc`, `/meeting-notes` and requests such as “Summarize this” read a long PDF or a 45-minute transcript one section at a time, then combine the notes. Progress reads **Summarizing section 2 of 4 · On this device…**. This takes several model runs, so a long file can take minutes. **Stop** ends it at once.

A specific answer comes only from the selected passages. If something seems missing, ask again with words that appear in the document. Both ways work on the material that was attached, so check the chip for how much of a long PDF is included.

Conversations keep recent completed exchanges, omit previous attachment bodies and drop older pairs when necessary. Attach the original again to ask about another detail.

## Summarize in Mail and Reader

Select a message in **Mail** or an article in **Reader** and press **Ctrl+Shift+S**, or choose **Summarize** in the reading toolbar. A card named **Summary · On this device (Qwen 3 · 4B)**, with the model you use, opens above the text with three or four short points. **Stop** cancels while it works. **Copy Summary** and **Dismiss** follow when it is ready.

Summarize uses only a verified model you downloaded in **On-Device Models**. It never falls back to a subscription agent or to Other Model Services, even when one of those is your Default Assistant, so it cannot send your mail or reading history off this computer. Restricted messages cannot be summarized. The card clears when you open another message or article and when the screen locks.

If no model is installed, the card offers **Set Up On-Device Models…** and **Ask Assistant…**. The second stages an unsent draft, so you can check the destination before anything is sent.

## Choosing a model and processor

Before downloading, compare the disk size with the separate memory estimate. The estimate allows the size of the weights plus about 1 GiB for the runtime and context, and more for a [longer context](#long-documents-and-transcripts), as in the startup check. Actual residency depends on the processor and the request. **Recommended** is a starting point based on installed memory, available CPU threads and, for the largest model, [speed](#when-the-26b-is-recommended). **Compatible** leaves room for a choice of model family or size. **Demanding** warns when memory headroom is small or the larger models may respond slowly, and when **Optimize** measured fewer than 10 tokens a second. Apart from that measurement, these are estimates. For a speed measurement on this computer, download a model and run **Optimize**.

### When the 26B is recommended

Two computers with 32 GB can differ a great deal. Gemma 4 · 26B A4B needs 28 GB of installed memory, eight threads and one sign that it will be quick:

- **Optimize** measured at least 10 tokens a second with it. This result outranks the others: below 10, Settings recommends a smaller model.
- Main memory copies at 80 GB/s or more, as in an Apple M1 Pro (105). Settings measures this once in the background, in about half a second, and only on a computer with enough memory for the model.
- A graphics card has room for the whole model, which a 16 GB card does. AMD and NVIDIA cards are read. Intel cards are left to **Optimize**.
- **Optimize** measured at least 20 tokens a second with Qwen 3 · 4B on the CPU or on graphics that share main memory. A graphics card does not count here, because the 4B can fit on a card that the 26B does not.

Without a sign, Qwen 3 · 4B is recommended. The 26B stays available and says that replies may be slow. Generation speeds measured with it, in tokens a second:

| Computer | Built-in graphics | 4 GB graphics card | CPU |
| --- | --- | --- | --- |
| MacBook Pro, M1 Pro, 32 GB | 20 | None | 22–25 |
| ThinkPad Z16, Ryzen 9 PRO 6950H, Radeon RX 6500M, 32 GB | 27 | 13 | 9.5 |

A model larger than 5 GB is tested as soon as it is downloaded, because the first guess can be wrong: on the ThinkPad the built-in graphics are twice as fast as the card. **Stop** ends the test and keeps the download.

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

Use **Unload Now** in Settings or **Activity Monitor → System → Unload Model** to release an idle model immediately. **Remove** deletes the download. Neither action erases Assistant's conversation history.

Activity Monitor shows the processor actually in use, recent completed requests on this worker and the time since its last answer. Speed uses reported generation timings or the service's token count divided by elapsed request time. Without token accounting it is unavailable. RAM is sampled resident memory across the isolated worker processes and can count shared pages more than once. VRAM comes from per-client graphics driver accounting where available. Shared graphics memory may overlap with RAM. These samples can miss peaks. Paused samples and exports omit the model.

## What Optimize measures

The test starts each processor separately and asks it to count twice, without using any conversation. Startup includes loading or compiling the model. Cold time to first token includes startup up to the first visible text. Warm time starts with the second request on the same worker. Speed is from the warm request. For the short exchange used by Automatic, the test adds startup, the first completion and twice the second completion time to approximate a short exchange. The test leaves no worker running. Its result estimates performance on short requests and does not assess answer quality.

Package energy covers startup and both requests when Linux exposes readable, comparable CPU package counters. It includes other work, can miss discrete graphics and cannot establish whole-computer efficiency. Missing, restricted or ambiguous readings are unavailable. The desktop never asks for extra access or changes permissions to obtain them.

Only processor IDs, numerical results and the measured memory speed are saved under `$XDG_CACHE_HOME/lumenstep/inference` (normally `~/.cache/lumenstep/inference`). A changed model, processor inventory, driver fingerprint, kernel, CPU allocation or runtime can invalidate the comparison. Run **Optimize** again after an upgrade. The speed it found still counts toward the recommendation until then. A canceled test leaves the previous completed comparison intact. Old single-processor results are ignored. Experimental processors are eligible only after winning the current model’s comparison.

## Intel NPU (experimental)

On an amd64 PC with a working Intel NPU, install the matching `lumenstep-inference-openvino` package alongside `lumenstep-inference`. From an amd64 build or release bundle, run `sudo apt install ./lumenstep-inference_*.deb ./lumenstep-inference-openvino_*.deb` in the package directory. Other PCs need only the standard package. The add-on reuses the existing model files.

In **System Settings → Actions & AI**, choose **Optimize** for an installed Qwen 3 model or Gemma 3 · 4B. Gemma 3 · 1B stays on CPU or Vulkan. The NPU trial can take several minutes to compile the model. Stop the job in Activities if needed. If the NPU wins, the result names **Intel NPU · OpenVINO**. Check Activity Monitor to see when it is actually used. LumenStep keeps no persistent compiled model cache.

An ordinary request tries the NPU only after it wins **Optimize** for that model. If startup fails, the worker tries Vulkan and CPU locally. Run **Optimize** again after changes to the drivers, model or runtime. Idle unloading, cancellation and Battery Saver apply to all processors.

If the NPU is skipped, check that the kernel's `intel_vpu` driver and firmware are working, your account has read and write access to its `/dev/accel/accelN` node, and Intel's Level Zero NPU driver and compiler are installed in `/usr/lib/x86_64-linux-gnu`. The package depends on Debian's Level Zero loader. It does not install vendor drivers or change device permissions. Consult the [Intel Linux NPU driver guide](https://github.com/intel/linux-npu-driver/blob/main/docs/overview.md) for hardware requirements and the [llama.cpp OpenVINO notes](https://github.com/ggml-org/llama.cpp/blob/v1.2.0/docs/backend/OPENVINO.md) for limitations. Physical NPU inference on Debian 13 still needs validation.

## AMD Ryzen AI (experimental)

This add-on targets XDNA 2 on amd64 PCs with AVX-512F. Settings checks for PCI device `1022:17f0`, the `amdxdna` driver and read/write access to its `/dev/accel/accelN` node. First-generation XDNA and systems with only Radeon graphics use the normal Vulkan and CPU paths. Physical NPU inference on Debian 13 still needs validation.

Check the [FastFlowLM Linux requirements](https://fastflowlm.com/docs/install_lin/) for kernel, firmware and locked memory limits before installing. Stock Debian 13's 6.12 kernel alone is insufficient. FastFlowLM calls for Linux 7 or later or a compatible backported driver and NPU firmware 1.1 or later. The add-on bundles XRT. It leaves the kernel, firmware, permissions and system limits alone.

1. In a matching amd64 package directory, run `sudo apt install ./lumenstep-inference_*.deb ./lumenstep-inference-ryzen_*.deb`.
2. Download **Qwen 3** in **System Settings → Actions & AI → Local AI → On-Device Models**. Keep this original GGUF for local fallback. Gemma stays on the standard runtime on these PCs.
3. Under **Ryzen AI Acceleration**, download the extra files for the same model. Allow an additional 0.70 GB for 0.6B, 1.71 GB for 1.7B or 3.30 GB for 4B. The [pinned files](../desktop/local_ryzen.py) come from FastFlowLM on Hugging Face. The NPU uses a different quantization, so answers may differ. **Remove** in this section deletes only the extra files. You can remove them even after removing the original model or the add-on.
4. Choose **Optimize** beside the original model. This compares cold and warm requests on the available processors. If Ryzen AI wins, Activity Monitor shows **Ryzen AI · NPU** while it runs. Run **Optimize** again after changing the files, runtime or drivers.

Keep choosing **On This Device** and the original model in Assistant. The worker verifies all four extra files before launch and checks the loaded model and processor before sending text. FastFlowLM's loopback server runs inside the worker's private network namespace. It opens no port on the host and exits with the worker on cancellation or unload. Startup failures fall back to Vulkan or CPU locally. Requests that need a grammar or Desktop MCP tools, including console plans and tool-enabled Assistant turns, use llama.cpp.

## Snapdragon on Linux arm64 (experimental)

The local add-on can test **Hexagon NPU** and **Adreno OpenCL** separately. Neither has been validated on physical hardware in LumenStep. Keep the ordinary `lumenstep-inference` package installed. No add-on is needed for Vulkan or CPU.

**Before you build.** The [upstream Linux build](https://github.com/ggml-org/llama.cpp/blob/v1.2.0/docs/backend/snapdragon/linux.md) needs arm64 with FP16 and dot product instructions. LumenStep also checks the Qualcomm device tree. A Snapdragon name alone is insufficient. Check the applicable row on the target computer.

| Processor | Required on the host |
| --- | --- |
| Hexagon | A running CDSP with compatible kernel, firmware, unsigned process support and DSP queues. The account needs read access to the nonsecure `/dev/fastrpc-cdsp` and read/write access to `/dev/dma_heap/system`. Install matching board support, including [FastRPC](https://github.com/qualcomm/fastrpc) and the [DSP binaries](https://github.com/linux-msm/hexagon-dsp-binaries). Debian 13 backports provides [libfastrpc1](https://packages.debian.org/trixie-backports/arm64/libfastrpc1/filelist) and [fastrpc-support](https://packages.debian.org/trixie-backports/fastrpc-support) in contrib, plus board-specific packages in non-free-firmware. The support package supplies daemons and device rules for the `fastrpc` group. Stock Debian 13 alone is insufficient. |
| Adreno | An accessible `msm` or `msm_drm` render node and a compatible Linux Adreno ICD at `/usr/lib/aarch64-linux-gnu/libOpenCL_adreno.so.1`. The [OpenCL backend](https://github.com/ggml-org/llama.cpp/blob/v1.2.0/ggml/src/ggml-opencl/ggml-opencl.cpp) checks OpenCL C 2 or later, FP16 and subgroup support. Debian's [ICD loader](https://manpages.debian.org/trixie/ocl-icd-libopencl1/libOpenCL.7.en.html) alone cannot provide the driver. KGSL-only devices and Android drivers are outside this integration. |

Hexagon discovery is limited to the Debian board layouts for Hamoa IoT EVK, Glymur CRD, IQ9075 EVK (Lemans) and IQ8275 EVK (Monaco). The board's `fastrpc_shell_unsigned_3` must be present under `/usr/share/hexagon-dsp`. Do not substitute another board's files or grant access to secure DSP nodes. Consumer Snapdragon laptops need their own verified board mapping and working FastRPC stack before they can be tried. The upstream build includes HTP v73, v75, v79, v81 and v85 libraries. An architecture query failure, unsupported device or failed DSP operation invalidates the trial.

**Build for local use.** From a checkout matching your base package, download [llama-b13368-bin-linux-arm64-snapdragon.tar.gz](https://github.com/ggml-org/llama.cpp/releases/download/b13368/llama-b13368-bin-linux-arm64-snapdragon.tar.gz) yourself after reviewing [the distribution notes](../LICENSING.md). Run these commands from the project root. Install only on the target arm64 test system.

```sh
desktop/package-snapdragon /path/to/llama-b13368-bin-linux-arm64-snapdragon.tar.gz
sudo apt install ./build/snapdragon/lumenstep-inference-snapdragon_*.deb
```

The builder checks the SHA-256 before unpacking the archive, keeps the linked worker and libraries together and writes outside the release directory. It includes no models or host drivers. Model downloads contain no executable code. Before upgrading the base package, rebuild the add-on for the new version or remove it. To revert, remove `lumenstep-inference-snapdragon` and run **Optimize** again.

**Try it.** In **System Settings → Actions & AI → Local AI → On-Device Models**, download **Qwen 3 · 0.6B** or **1.7B**, then choose **Optimize**. Both reuse the verified Q8_0 GGUF. [Hexagon](https://github.com/ggml-org/llama.cpp/blob/v1.2.0/ggml/src/ggml-hexagon/htp-repack.cpp) and [OpenCL](https://github.com/ggml-org/llama.cpp/blob/v1.2.0/docs/backend/OPENCL.md#datatype-supports) handle this quantization. Larger mixed quantizations and SmolVLM stay on the standard runtime on these systems. Some operations may still run on CPU.

Each experimental processor must win the model's comparison. Before sending a prompt the worker checks the selected device, nonzero layers and device-resident model weights. Hexagon also requires a nonempty, timed [DSP operation batch](https://github.com/ggml-org/llama.cpp/blob/v1.2.0/ggml/src/ggml-hexagon/ggml-hexagon.cpp#L1868) during warm-up and a fresh batch for each request, including both measurements. The runtime consumes diagnostics in memory and discards them. Profiling overhead counts toward the measurement. A missing prerequisite skips the processor. A failed trial shows **Test failed**. If a winning device cannot start or prove its identity later, the worker tries Vulkan and CPU locally.

**What has been checked.** With Debian 13 arm64 libraries under QEMU, the verified server rejects both devices without drivers. With the [FastRPC 1.0.10 backport](https://packages.debian.org/trixie-backports/libfastrpc1) it can list HTP0 with zero memory even after a failed capability query. Opening the DSP session then fails. This is why the desktop rejects a guessed HTP version and checks returned work.

**Hardware acceptance.** Use a disposable session offline with the matching base package and verified weights. Run each applicable check separately. Add `--all-devices` to require every discovered processor to pass.

```sh
nice -n 15 desktop/models-hardware-test build/packages/lumenstep-inference_*.deb \
  qwen3-0.6b /path/to/Qwen3-0.6B-Q8_0.gguf \
  --hexagon-package build/snapdragon/lumenstep-inference-snapdragon_*.deb
nice -n 15 desktop/models-hardware-test build/packages/lumenstep-inference_*.deb \
  qwen3-0.6b /path/to/Qwen3-0.6B-Q8_0.gguf \
  --adreno-package build/snapdragon/lumenstep-inference-snapdragon_*.deb
```

Record the board, kernel, firmware, driver versions, model and processor results. Require a verified reply from the requested backend even if another processor wins. Check reply quality, Activity Monitor, cancellation, idle unload and restart. Repeat with the add-on removed to verify local fallback. A successful arm64 loader test under emulation does not qualify a board.

## Where data goes

Settings downloads pinned GGUF files from Hugging Face and verifies the byte count and SHA-256 before publishing them in `$XDG_DATA_HOME/lumenstep/models` (normally `~/.local/share/lumenstep/models`). The [catalog](../desktop/local_models.py) identifies each source and revision.

The shell starts `llama-server --offline` in a Bubblewrap sandbox (`bwrap --unshare-all`) with a private network namespace, read-only weights, a temporary home and a private Unix socket. Nothing in the sandbox can reach the network, the session bus, the Desktop MCP socket or your documents. Assistant passes selected text, prepared image pixels or allowed tool results over the private socket. It keeps the usual local conversation history. It does not replay the image or original audio on later turns. A failed local request stays local. Start a new conversation to use an online agent.

The model runs offline, but a tool can still act on the desktop once you approve it. Read an approval as you would for any other agent.

**Other Model Services** lives under **System Settings → Actions & AI → Connections** (linked from the bottom of **On This Device**) and connects to an existing Ollama, Gemma 3 snap or Qwen 3 snap on the standard loopback ports 11434, 8328 and 8338. Connect only to services you trust. They can forward prompts online and manage their own memory, so they get no desktop tools or folders, and Summarize in Mail and Reader never uses them. Choose **Refresh** to update the list of models. Disconnecting leaves the service running.

## Extending the local runtime

The base `lumenstep-inference` package remains required for CPU fallback. Register a trusted discovery function in `ACCELERATORS` in [local_backends.py](../desktop/local_backends.py). The runtime reserves the ID `cpu` and appends the CPU after all accelerators. It receives the packaged runtime directory and model path. Yield a `Device` for each compatible processor, or none if the model or driver is unsupported. Each device identifies a packaged runtime and supplies a hardware and driver fingerprint. A `llama-server` device can supply a read-only ggml plug-in, device options and `GGML_` variables. [FastFlowLM](../desktop/local_ryzen.py) uses a dedicated launch path and a private socket relay. Use a stable ID independent of the display label.

`desktop/local_runtime.py` owns the sandbox, private socket, sequential calibration and worker lifetime. Each worker can access at most one render or accelerator node. Only the Hexagon worker can also access the system DMA heap and the read-only Debian DSP files. The `_DRIVER_FILES` allowlist limits extra read-only driver mounts to `/sys`, `/usr/share/vulkan` and `/usr/share/libdrm`. A saved preference only selects a discovered ID. Changing the model, device mapping, driver fingerprint, kernel or runtime invalidates the result. Users who calibrated before this change can run **Optimize** again. See `desktop/test_local_runtime.py` for a test backend with a separate runtime package.

## Verification

Run the suites from the project root:

```sh
python3 -B desktop/test_local_policy.py      # placement policy and power modes
python3 -B desktop/test_local_metrics.py     # memory estimates and telemetry
python3 -B desktop/test_local_backends.py    # CPU, Vulkan and NPU discovery
python3 -B desktop/test_local_models.py      # catalog, downloads and services
python3 -B desktop/test_local_runtime.py     # sandboxed worker
python3 -B desktop/test_local_agent.py       # Safe Mode desktop tools
python3 -B desktop/test_local_context.py     # recognition, passages and sections
python3 -B desktop/test_local_summarize.py   # Mail and Reader summaries
python3 -B desktop/test_runtime_isolation.py
```

The runtime suite needs unprivileged user namespaces and Bubblewrap. Use `bash desktop/models-ui-test`, `bash desktop/assistant-test` and `bash activity/test.sh` for the native walkthroughs. These use disposable fixtures. For a hardware check use a disposable personal session, download a model, disconnect from the network, run Optimize, send two requests separated by an unload and check that GPU memory returns after unloading. Stop an active response and retry. Never use a real account as the test fixture.

With a trusted local package and an already downloaded copy of the exact catalog weights, run `nice -n 15 desktop/models-hardware-test build/packages/lumenstep-inference_*.deb qwen3-4b /path/to/Qwen3-4B-Q4_K_M.gguf`. Add `--all-devices` to exercise each discovered device individually and verify its stable device id after calibration. This unpacks the runtime and copies the model into a temporary profile. It runs calibration sequentially and exercises streaming through the Assistant driver, unloading from Activity Monitor's service, cancellation, restart and Battery Saver. The follow-up answer is printed for inspection.

For vision, supply both pinned files from the same download. Each processor must identify two differently colored rectangles from the pixels. No text recognition runs during this check.

```sh
nice -n 15 desktop/models-hardware-test build/packages/lumenstep-inference_*.deb \
  smolvlm-500m /path/to/SmolVLM-500M-Instruct-Q8_0.gguf \
  --projector /path/to/mmproj-SmolVLM-500M-Instruct-Q8_0.gguf --all-devices
```

On a Ryzen AI machine, place the four matching `ryzen-<model-id>-*` files from the disposable download directory beside the GGUF. Run, for example, `nice -n 15 desktop/models-hardware-test build/packages/lumenstep-inference_*.deb qwen3-0.6b /path/to/qwen3-0.6b.gguf --ryzen-package build/packages/lumenstep-inference-ryzen_*.deb`. The test requires a response from the selected NPU and fails if another processor answered in its place. Check Activity Monitor, idle unload and cancellation on that machine as well.

On an Intel NPU machine, also pass `--openvino-package build/packages/lumenstep-inference-openvino_*.deb`. This requires a discovered NPU and a successful response from every processor, even if a different one wins calibration. Check that Activity Monitor reports the same device and that cancellation during compilation leaves no worker running.
