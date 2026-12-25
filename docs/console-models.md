# Models and AI in Terminal

Open [Lumen](console.md) in a personal session and type **/models** or **/ai**. Both commands open the same dashboard. Looking around reads local metadata. It never starts a model, downloads files, signs in or asks a provider for its models.

Use **↑** and **↓** or the wheel to move. Type to filter. Select a model and press **Return** for its capabilities and processor candidates. Press **→** or right-click for actions. **Esc** backs out. **Ctrl+R** refreshes or retries after a disconnect.

## Choose where new requests go

* **New chats** opens **Preferences**. Under **New chats**, select a provider, model and effort, then save. Choose **Assistant default** to follow the desktop choice. A specific chat preference overrides the default.
* **Assistant default** opens **System Settings → Actions & AI**. That preference also affects native Assistant and writing tools.
* **Set local default** on an installed model changes which model new On This Device requests use. Existing conversations keep their model.
* **Local Only** restricts new console AI sends to managed **On This Device** inference. Select the row, press **Return**, read the review and press **y**. Cloud agents and external services, including loopback servers, are blocked. A conflicting preference needs a new selection. If there is no usable local model, the request stops. Turning the setting off permits external sends again. Check the destination at send review.

Local Only also turns off desktop tools for new console requests. When it is off, check the tool and folder access in the chat review. [See the scope of Local Only](console-policy.md).

Local Only leaves running turns and the native Assistant app unchanged. A draft opened in Assistant follows Assistant's own controls when sent.

## Inspect the worker

The dashboard lists installed [managed text models](local-models.md). File sizes describe disk space. For downloads, terms and processor optimization, use **System Settings → Actions & AI**. Preview has no model inventory. A missing inference runtime or an empty inventory leaves the preferences accessible in a personal session.

* **On This Device** shows the shared worker's processor. Open it for request count, fallback and idle release information.
* **Live speed** uses reported tokens per second when available. With only a final token count, the completed rate includes prompt processing. Otherwise the measured rate is output characters divided by elapsed request time. **Last speed** belongs to the last request on this worker.
* **Worker memory** sums resident memory across the sandbox. Shared pages can count more than once. **Graphics memory** appears when the driver reports usable numbers.
* **Context used** includes prompt and output tokens. A dash means the runtime has yet to report a usable count. Some backends report usage only at the end or omit it entirely.
* **Candidates** lists compatible CPU, Vulkan GPU and NPU runtimes. Availability depends on the model, packages, driver and device access. An NPU must win **Optimize** before normal use. Placement can change between requests.

## Load, test and release a model

Open **→** on an installed model. Review the named operation, scroll to the end if needed and press **y** to confirm. **Esc** cancels. Paste and Return cannot approve a review. If a model or worker changes, select it again.

**Load** verifies the model and starts the isolated worker without sending text. **Benchmark** runs one local request, loading the selected model if needed. It asks for the numbers 1 to 20, limits the reply to 32 tokens and discards the text. The result shows output length and elapsed request time, excluding loading. It leaves saved Optimize results unchanged.

Each job has a 60-second budget including verification and startup. Closing the dashboard leaves an accepted job in Live Activities. Use **Stop** there or on **Local job**. Reopen the dashboard for the latest result. Battery Saver, idle release and memory pressure can unload a worker automatically.

**Unload** releases only the reviewed idle worker. It keeps files and conversation history. Wait for a busy worker, then unload it before loading another model.

## Verification

Run `python3 -B -m unittest test_console_models test_local_runtime` from `desktop/` in an isolated test environment with Bubblewrap and user namespaces. The tests use disposable files and a stand-in inference server. They cover narrow and monochrome displays, keyboard and pointer actions, stale reviews, missing telemetry, privacy changes, cancellation and worker reuse.
