# Local Only in Lumen

Open `/models` or `/ai` and turn on **Local Only** to keep new [console](console.md) AI requests on this computer. The setting starts off. It applies across console windows that use the same desktop session.

Use `/chat new` to start with **On This Device**. Check the model and message before confirming. If you pinned a different provider in **/preferences → New chats**, select an installed model there or clear the preference. Lumen keeps existing conversations with their original provider. You can read an online conversation or stop its current turn without sending another message.

* **Chat and plans** use installed [on-device models](local-models.md). The console can attach text, including locally recognized text from an image. While Local Only is on, the console gives the worker no desktop tools or access to attached folders. You can still review and attach text yourself.
* **Comparisons and teams** need at least two installed models. Each assignment, handoff, follow-up and synthesis goes through the same checks.
* **Local planning** also supports a manually installed model in an offline sandbox. Ordinary desktop commands and rule-based plans work without a model.

If a model is missing, install one in **System Settings → Actions & AI**. A failed request never switches to a subscription, custom agent or external service. This includes Ollama and Snap services listening on this computer, which can forward prompts online.

## Where the setting applies

The broker checks the destination during review and again before starting a provider from its queue. Turning on Local Only blocks pending online submissions. An already dispatched turn can continue. Use **Ctrl+X** in chat to review stopping it. Messages already sent stay in Assistant history.

The setting covers AI requests from this console. **/ask** opens an unsent draft in Assistant. Sending from Assistant, writing tools or another app follows that app’s settings. Model downloads, SSH sessions, commands you run and other network activity are separate.

The desktop stores a single Boolean in `$XDG_CONFIG_HOME/lumenstep/console/local-only.json` (normally under `~/.config`). The folder and file must belong to you with permissions `0700` and `0600` respectively. An unreadable, unsafe or malformed setting keeps Local Only on. Check those permissions and save your choice again in **/models**. Resetting other console preferences leaves this file alone.
