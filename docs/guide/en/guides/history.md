---
title: History and organization
description: What Deck records, and how to rename, tag, keep, delete, export, and store your history.
---

## What Deck records

Deck records everything you copy: text, rich text, images, files, links, colors, and code. Each item appears as a card in the panel with the app it came from and when you copied it.

Use the chips above or beside the list to filter by kind: **All**, **Text**, **Images**, **File**, and **Important**, plus any tags you create.

To stop recording for a while, choose **Pause Recording** in the menu bar menu.

## Layout

By default the panel sits at the bottom of the screen with cards in a row. To use a side panel with a vertical list:

1. Open **Settings › General**.
2. Set **Layout Mode** to **Vertical Mode**.
3. Set **Vertical Panel Side** to **Left** or **Right**.

Deck closes the panel when you change the layout. Open it again to see the new layout.

In the vertical layout, turn on **Compact List** to show each item on one line.

## Keep items: Important and Temporary

Right-click an item to change how Deck treats it:

- **Mark as Important** puts the item at the front of the list under **All**, before the rest of your history, and keeps it out of automatic cleanup. A pin on the card shows that it is important. Choose **Remove Important** to put it back where it was.
- **Mark as Temporary** deletes the item right after you paste it. Choose **Remove Temporary** to undo it.

You can also drag an item onto the **Important** chip. The chip lists only the important items.

New items appear behind the important ones. Deck still opens with your newest item selected, and **⌘1** to **⌘9** count from the first item behind the important ones. Press **←**, or **↑** in the vertical layout, to reach the important items from there. Searches, tags, and the other chips keep their own order.

## Select several items

- **⌘-click** items to add or remove them one at a time.
- **⇧-click** an item, or press **⇧** with an arrow key, to select everything from the last item you chose.
- Press **⌘A** to select all items in the list.

Numbers on the items show the order you chose them in, and the bar below the list shows how many are selected. **Return** pastes them all, **⌘C** copies them, and **⌫** deletes them after asking. Press **Esc** to end the selection.

## Edit the text of an item

Select a text item and press **⌘E**, or right-click it and choose **Edit Text…**. The panel stays open behind the editor. Press **⌘S** to save. The item keeps its place, title, and tag.

## Rename an item

1. Right-click the item and choose **Rename**.
2. Type a title and press **Return**. Press **Esc** to cancel.

Clear the title to remove it. Titles show on the card and are included in search.

## Tags

Tags group items. In the item menu they are called groups.

1. Click the **+** button at the end of the chip row.
2. Type a name, such as `Work`, and press **Return**.
3. Drag the item onto the tag. Or right-click the item, choose **Add to Group**, and pick the tag.

Right-click a tag chip to choose **Edit**, change its color, or **Delete** it. Deleting a tag keeps its items in your history. To take an item out of a tag, right-click it and choose **Remove from Group**.

Press **Tab** and **⇧Tab** in the panel to move between chips.

To see only the items copied from one app, right-click an item and choose **Show Items from “App”**. Press **Esc** to show all items again.

## Delete items

Select an item and press **⌫** to delete it. To ask for confirmation first, turn on **Ask Before Deleting** in **Settings › General**. Deck always asks before deleting several items.

With the history list focused, press **⌘Z** before closing the panel. Each press undoes one deletion, newest first. Items deleted together come back together, in their original places. If the list is empty, you can also click **Undo Deletion**. Undo leaves the system clipboard and your current filter alone. If you copied an item again, Deck keeps the newer copy.

With iCloud sync on, Deck syncs deletions as usual. Undo syncs the restored items to your other devices. The undo history stays on this Mac.

Deck keeps up to **32 MiB** of undo data in memory across all deletions in the open panel. It drops the oldest whole deletions first. Closing the panel, locking your Mac, changing storage or protection, clearing history, or low memory releases undo data. A file copied from Finder needs only its path.

Deck warns you before a permanent deletion, including when a selection exceeds the budget or deleting an item also removes its received files. Confirming it clears previous undo data. Automatic cleanup and **Clear All Data** cannot be undone.

## Keep history for a set time

Open **Settings › Storage**. Under **History**, choose **Keep Items For**:

- 1 day
- 3 days
- 7 days
- 14 days
- 30 days (default)
- 90 days
- 1 year
- **Keep Forever**

Deck deletes older items after you close the panel. Items with a tag, including **Important**, are kept.

### Clean up now

In **Settings › Storage**, under **Maintenance**, click **Optimize** to remove expired items and items whose files are missing, and to optimize the database. For five minutes afterward you can undo the cleanup.

## Storage location

Your history is stored in `~/Library/Application Support/Deck`. **Settings › Storage** shows the location and an **Open** button.

To store it elsewhere, such as on an external disk:

1. Open **Settings › Storage**.
2. Turn on **Use Custom Storage Location**.
3. Click **Select...** and choose a folder.

Deck copies your existing data to the new folder and keeps the original. Delete the original yourself once everything looks right.

## Export, import, and clear

Under **Data Management** in **Settings › Storage**:

- **Export Clipboard History** saves your history as a JSON file. The file is not encrypted, so keep it somewhere safe.
- **Import Clipboard History** restores items from a file you exported.
- **Clear All Data** deletes your whole clipboard history. Deck asks you to confirm, and this cannot be undone.
