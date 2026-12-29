---
title: Keyboard shortcuts
description: Every keyboard shortcut in Reqly, on the Mac, on Windows and on Linux.
---

Most shortcuts are the same on all three systems, with Ctrl on Windows and Linux for ⌘ on the Mac, Alt for ⌥, Shift for ⇧ and Enter for ↩. A dash means that system has no shortcut for it. On the Mac and Windows, the menus show shortcuts beside their commands. On Linux, the main menu, the ☰ button at the top of the sidebar, shows them beside its items, and **Main Menu › Keyboard Shortcuts** (Ctrl+?) lists them.

In its menus and tooltips, Reqly for Linux writes some keys the other way round, such as Shift+Ctrl+E for Ctrl+Shift+E, and calls Enter Return. They're the same keys.

## Capturing

| Mac | Windows | Linux | What it does |
|---|---|---|---|
| ⌘R | Ctrl+R | Ctrl+R | Start or stop capturing |
| ⌘K | Ctrl+K | Ctrl+K | Clear traffic |
| ⇧⌘D | Ctrl+Shift+D | Ctrl+Shift+D | Open the Devices window |

## Requests

| Mac | Windows | Linux | What it does |
|---|---|---|---|
| ⌘F | Ctrl+F | Ctrl+F | Search requests |
| ⇧⌘C | Ctrl+Shift+C | Ctrl+Shift+C | Copy the URL |
| ⌥⌘C | Ctrl+Alt+C | Ctrl+Alt+C | Copy as cURL |
| ⌘1 to ⌘6 | Ctrl+1 to Ctrl+6 | Ctrl+1 to Ctrl+6 | Show the Overview, Request, Response, Raw, Timing or Messages tab |

## Files

| Mac | Windows | Linux | What it does |
|---|---|---|---|
| ⌘N | Ctrl+N | Ctrl+N | New request |
| ⌘O | Ctrl+O | Ctrl+O | Open a session or a HAR file |
| ⌘S | Ctrl+S | Ctrl+S | Save the session |
| ⇧⌘E | Ctrl+Shift+E | Ctrl+Shift+E | Export as HAR |

## Rules

| Mac | Windows | Linux | What it does |
|---|---|---|---|
| ⌥⌘R | Ctrl+Alt+R | Ctrl+Alt+R | Show the Rules window |
| ⇧⌘B | Ctrl+Shift+B | Ctrl+Shift+B | Turn breakpoints on or off |
| ⇧⌘T | Ctrl+Shift+T | Ctrl+Shift+T | Turn slow network on or off |
| ⌘↩ | Ctrl+Enter | Ctrl+Enter | Continue the paused request or response |
| ⌥⌘↩ | Ctrl+Alt+Enter | Ctrl+Alt+Enter | Continue everything that's paused |

## Reqly's windows

| Mac | Windows | Linux | What it does |
|---|---|---|---|
| ⌘0 | — | — | Show the main window |
| ⌘, | Ctrl+, | Ctrl+, | Settings |
| ⌘? | F1 | F1 | Reqly Help, which on Windows and Linux opens these pages in your browser |
| — | — | Ctrl+? | List the keyboard shortcuts |
| — | — | F10 | Open the main menu |
| ⌘W | Ctrl+W | Ctrl+W | Close the window |
| ⌘Q | Ctrl+Q | Ctrl+Q | Quit Reqly |

On Windows, to show the main window again, double-click Reqly's icon in the notification area, choose **Open Reqly** in its panel, or open Reqly from the Start menu. While the icon shows, closing the window leaves Reqly running there. Ctrl+Q quits it.

On Linux, Ctrl+W closes Reqly's other windows, such as a file's window, New Request, Rules or Devices, but never the main window, so one key never ends your session by accident. To show the main window again, choose **Main Menu › Show Live Traffic** in a file's window, choose **Open Reqly** in the menu of Reqly's icon in the notification area, or open Reqly again from your desktop's apps. While the icon shows, closing the main window leaves Reqly running there. Ctrl+Q quits it.

## Elsewhere

| Mac | Windows | Linux | What it does |
|---|---|---|---|
| ⌘↩, or Return in the URL field | Ctrl+Enter, or Enter in the URL box | Ctrl+Enter, or Enter in the URL field | Send, in a new request's window |
| Delete | Delete | Delete, rules only | Remove the selected rule, or the selected item in a Settings list |

On the Mac and on Linux, ← and → fold and unfold a device in the sidebar.

On Windows:

- To fold a device in the sidebar, click the arrow beside it.
- In **Settings › HTTPS**, Delete doesn't remove a host. Click the trash button beside it.
- Esc closes the notification-area panel.

On Linux:

- F9 shows or hides the sidebar, at any width. ← and → fold and unfold its sections too.
- Typing while the list has the focus starts a search. Esc closes the search bar, which clears the search.
- In a narrow window, Esc or Alt+← goes back from the details to the list, and Esc hides a sidebar shown over the list.
- Shift+F10, or the Menu key, opens the menu of the request, rule or message that has the focus, or of Pinned or a device in the sidebar.
- In New Request, Ctrl+L goes to the URL field.
- In a rule's editor and the script editor, Ctrl+Enter saves. In the script editor, Ctrl+F finds, Ctrl+G and Ctrl+Shift+G go to the next and previous match, and Esc closes Find.
- In a JSON or XML tree, → or + opens a row, and ← or − closes it.
- When Delete removes a rule, Reqly says **Rule deleted**, with **Undo**. In Settings, Delete removes nothing: click the trash button beside a host or a `.proto` source, or **Remove** in a reverse proxy's or a client certificate's editor. On the Rules window's Slow Network page, click the **−** button beside a host.
