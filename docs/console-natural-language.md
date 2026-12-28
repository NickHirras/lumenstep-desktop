# Ask Lumen in plain English

Open **Lumen** and type `What's hogging my RAM?` at the prompt. Press **Enter**. Lumen shows memory use and the largest processes it can see. Try `My laptop is running like crap today` for a broader health check, or `My headphones stopped working` for audio and Bluetooth checks.

## Find more examples

Open `/examples` and type a topic such as `audio`, `PDF` or `presentation`. Use **↑↓** to choose an example. **Enter** or **Tab** puts it in the prompt. Edit it and press **Enter** again when you're ready. You can also start with `/examples memory`. From a shell, `lumen examples` lists the requests and `lumen examples power --json` includes the tips for matching entries.

For a presentation, try this request.

```text
Mute alerts for an hour and keep my laptop awake for 1h
```

Check the two timers. **e** edits a step. **Enter** opens the final review. **y** approves the changes. **Esc** goes back. Keep Awake prevents automatic suspend. Your screen can still lock. Open your slides separately. Lumen won't close other windows for you.

## How requests work

Lumen checks the wording on this computer first. It recognizes variations of common requests, including app names, times and amounts. The built-in rules work without a model or an Assistant account. A question can open a diagnostic report, a file search opens a list, and a change opens an [editable desktop plan](console.md#plan-a-desktop-task). If Lumen recognizes only part of a plan, edit or remove the other steps before approving it.

When nothing matches, press **e** to edit your words or **x** for examples. You can also try a model. These options need a desktop session with screen sharing off.

* **l** tries an optional model on this computer. Check the proposed steps alongside your request, then press **Enter** to open the plan editor. **Esc** cancels generation. A failed attempt never forwards the request to Assistant.
* **a** opens a new Safe Mode conversation and shows the full message, including the instructions Lumen added. Check the provider and press **y** only if you want to send it. Your provider may store the message and charge for the request. After the reply finishes, press **Ctrl+Y** with the input empty to inspect the proposal. See [Assistant proposals](console.md#ask-assistant-for-a-proposal).
* For a general question, **y** on the original list of choices fills in `/ask`. Press **Enter** to open an unsent draft in Assistant.

You can go straight to either planner with `/plan local REQUEST` or `/plan assistant REQUEST`. Use `/plan REQUEST` for the built-in parser alone. Shell previews with `--dry-run` or `--json` use the built-in parser.

Models can miss part of a request, choose the wrong action or get a number wrong. Compare the steps with what you asked for. Both model paths use the same local checks and final review as a typed plan. Sending a message and approving desktop changes are separate decisions. Keep passwords and other secrets out of requests.

## Set up the optional offline model

Download a [text model](local-models.md) in **System Settings → Actions & AI**. The console shares the desktop's offline worker and default local model. Try steps 3 and 4 below. The console never downloads a model on its own.

### Optional manual override

For a separate single-use setup you need Bubblewrap (`/usr/bin/bwrap`), a Linux CPU build of llama.cpp with `llama-completion` and a ChatML instruction model in GGUF format. Use trusted sources and check the downloads. We tested [llama.cpp b13706](https://github.com/ggml-org/llama.cpp/releases/tag/b13706) with [Qwen2.5-1.5B-Instruct Q4_K_M](https://huggingface.co/Qwen/Qwen2.5-1.5B-Instruct-GGUF).

1. Create `~/.local/share/lumenstep/console`. If you set `XDG_DATA_HOME`, use `$XDG_DATA_HOME/lumenstep/console` instead.
2. Put the extracted runtime in a folder named `llama.cpp` there. Keep `llama.cpp/llama-completion` executable alongside its shared libraries. Place the model beside that folder as `model.gguf`. Use a real directory and model file. Lumen rejects symbolic links for those two paths.
3. In Lumen, try `/plan local Could we have the brightness at 47 percent?`. Check the proposal. Press **Esc** to leave brightness unchanged.
4. To try the model automatically on eligible unmatched requests, open `/preferences`, choose **Local model → Try on no match** and press **s** to save. The default is **Ask each time**.

Each manual attempt runs in a separate sandbox with no network, home directory or desktop connection. It uses four CPU threads and stops after one minute. Use short, direct requests with explicit names and amounts. The local model can suggest up to eight commands. If the runtime is unavailable or the answer is incomplete, use **e** to rephrase or **x** to browse the built-in examples.
