# Quick Look in Lumen

At the [console](console.md) prompt, press **Ctrl+O** to browse your project or home folder. Type a few letters to narrow the list. Press **Return** to enter a folder and **←** to return to its parent with your filter and selection restored. The breadcrumb above the list shows where you are.

Select a file and press **Space**, or press **→** and choose **Quick Look**. You can also press **Space** on a file in `/files` or **Ctrl+O** on a file result in `/find`. Moving through the picker reads names and file information only. **Return** on a file in the picker fills the path.

**Space** or **Esc** closes the preview and returns to the list. **Tab** or **Return** opens the preview’s action menu. Press **Esc** in the menu to return to the preview.

| Preview | Controls |
| --- | --- |
| Plain text, Markdown and source code | Scroll with **↑↓** or the wheel. Use **Page Up**, **Page Down**, **Home** and **End** for longer files. |
| PDF | **Page Up** and **Page Down** turn pages. **Home** and **End** jump to the first and last pages. **←→** turn pages when the whole page fits. Each new page starts at **Fit**. |
| PDF, PNG and JPEG | Zoom with **+**, **−** or the wheel. When zoomed in, pan with the arrow keys. Press **0** to fit. |

Try opening a landscape photo and pressing **+**. In a terminal at least 80 columns wide and 17 rows high, the **Overview** thumbnail marks the center of the area you’re viewing. The dimensions above the preview describe the original picture in pixels, adjusted for orientation, or the PDF page in points. The file size covers the whole file. Quick Look leaves out camera, location and author fields.

Source files show line numbers and use the console’s syntax highlighting. A dotted line in the margin marks a continuation of a long line. Markdown and code use the same renderer as chat. Links stay inactive and code never runs.

## Actions

| Key | Action |
| --- | --- |
| **e** | Open a text file in Editor. |
| **r** | Reveal the file in Files. |
| **c** | Copy the full local path to the clipboard. Other applications may read it. |
| **a** | Put a text or image path in an unsent Assistant draft for review. PDFs are preview only. |

**Attach to draft** opens the attachment path field. Press **Return** there to read the attachment. Images default to local text extraction. Use **Tab** in the path field to choose image input explicitly. If you already chose a mode in that field, it stays selected. Add your message and press **Return** to review the destination and content. Only **y** in the send review sends it. **Esc** backs out. A change to the file requires a fresh review.

## Limits and privacy

Quick Look accepts UTF-8 documents and common source files up to 128 KiB. Text attachments still have an 8 KiB limit. Still PNG and JPEG files must fit within 16 MiB, 24 megapixels and 16,000 pixels per side. For image attachments the prepared JPEG must fit within 4 MiB.

PDFs can be up to 16 MiB and 4,096 pages. Quick Look renders one page at a time. It checks the file again before turning pages or acting on it. If the file changes, close the preview and select it again from a refreshed list.

Quick Look decodes each picture or page in a separate offline Bubblewrap process with no access to your home folder or desktop session. It keeps the scaled preview in memory and never runs OCR. For PDFs it checks up to 128 KiB of page text for credentials and shows only the rendered page. Larger text layers, pages over 14,400 points per side, password prompts and render jobs that take over three seconds are unsupported. If isolation or the local decoder is unavailable, the preview stays closed.

Hidden files, links, special files, protected credential paths and text with control characters or recognizable credentials are blocked. Credential detection cannot recognize every secret, especially in images. Check the full review before sending. Sharing or locking the desktop closes the private file view.
