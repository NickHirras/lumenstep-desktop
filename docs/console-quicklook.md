# Quick Look in Lumen

At the [console](console.md) prompt, press **Ctrl+O** to browse your project or home folder. Type a few letters to narrow the list. Press **Return** to enter a folder and **←** to return to its parent with your filter and selection restored. The breadcrumb above the list shows where you are.

Select a file and press **Space**, or press **→** and choose **Quick Look**. You can also press **Space** on a file result in `/find`. Browsing names does not read document contents. **Return** on a file in the picker still fills the path.

**Space** or **Esc** closes the preview and returns to the list. **Tab** or **Return** opens the preview’s action menu. Press **Esc** in the menu to return to the preview.

| Preview | Controls |
| --- | --- |
| Plain text, Markdown and source code | Scroll with **↑↓** or the wheel. Use **Page Up**, **Page Down**, **Home** and **End** for longer files. |
| PNG and JPEG | Zoom with **+**, **−** or the wheel. Pan with the arrow keys. Press **0** to fit. |

Markdown and code use the chat renderer. Links stay inactive and code never runs. The image preview uses a scaled copy in memory. Opening it does not run OCR.

## Actions

| Key | Action |
| --- | --- |
| **e** | Open a text file in Editor. |
| **r** | Reveal the file in Files. |
| **c** | Copy the full local path to the clipboard. Other applications may read it. |
| **a** | Put the path in an unsent Assistant draft for review. |

**Attach to draft** opens the attachment path field. Press **Return** there to read the attachment. Images default to local text extraction. Use **Tab** in the path field to choose image input explicitly. If you already chose a mode in that field, it stays selected. Add your message and press **Return** to review the destination and content. Only **y** in the send review sends it. **Esc** backs out. A change to the file requires a fresh review.

## Limits and privacy

Quick Look accepts UTF-8 documents and common source files up to 128 KiB. Text attachments still have an 8 KiB limit. Still PNG and JPEG files must fit within 16 MiB, 24 megapixels and 16,000 pixels per side. The prepared JPEG must fit within 4 MiB.

Hidden files, links, special files, protected credential paths and text with control characters or recognizable credentials are blocked. Credential detection cannot recognize every secret, especially in images. Check the full review before sending. Sharing or locking the desktop closes the private file view.
