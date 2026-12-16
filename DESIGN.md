# swiftTorrent transfer dashboard

## Purpose
Operate a mixed queue from a browser. Make it easy to tell what is moving, what is waiting and which transfer a control affects. Keep poster art specific to the media. With no match, show the type and title on a solid background.

## Layout
The application bar holds identity, connection, search and add. Current download and upload rates sit beside a graph of the last 30 samples. When the graph scrolls away, keep both rates in the sticky header. Compact mode keeps them there from the start. Pin the scrollable status filters just below it. On touch screens put search, filters, sort and Add within thumb reach. Search takes over the header while editing.

Respect each safe area separately. A cover screen can reserve a whole strip for system controls on just one side. On short screens, stack the rates beside a smaller graph. Keep the toolbar above the home indicator and leave room to scroll the last row clear of it.

Use a two-column gallery on phones and a flexible grid on wider screens. Covers are 2:3 with progress and status on the lower edge. The list keeps the same sort, controls and grouped series. Open details in a side sheet on wide screens and a draggable bottom sheet on phones. Preserve season disclosure, expanded episode controls and scroll position while data refreshes.

## Typography and colour
Use system fonts with tabular figures. Give titles and rates the strongest weight. Keep details quieter and reserve large type for the current rates and heading. The base is midnight (#0a111e), raised surfaces are slate (#131e30) and primary text is #f4f8ff. Sky blue (#81ceff) identifies downloads, torrents and selection. Mint (#6de7c4) identifies uploads and seeding. Amber (#ffbd83) marks Usenet. Pair colours with text or an icon.

## Motion
Let the selected poster travel into the detail sheet and back. Leave the source visible behind the dimmed backdrop. Follow a drag directly, then use distance and release speed to dismiss or spring back. Move visible cards between their old and new positions on user-driven changes. Keep controls still while reading. Interpolate traffic curves and progress as data arrives. Give completions brief feedback. Avoid idle animation, suspend polling in hidden tabs and respect both system and browser preferences for reduced motion.

## Mac queue and inspector

Use one full-width selection tint without outlines in the transfer list, including expanded episodes. Keep the main text in the system label colour and use a stronger secondary colour for numbers and supporting details. Keep the name, progress, speed and time columns aligned across series headers, episodes and individual rows. Hide the least important columns first when the inspector opens.

Use the same sliding selector for list and gallery, inspector tabs and add categories. Keep a 14-point gap between inspector tabs and content. The file summary, type menu and search stay in place as the file list scrolls. Distinguish skipped files with text and an unchecked control in both appearances.

Keep categories under All Transfers, activity and source filters in the queue heading and Organise separate from the queue. Use standard system typography throughout, including the wordmark. Spell out Torrent and Usenet. Give an expanded series one tinted area and indented season and episode rows. Keep separators on season headings only. In the gallery, follow one poster into the show and return to its position. Pointer movement tilts the cover, shifts its light and separates artwork from controls. Keep the hit area still. Spring transitions follow the user’s actions and honour Reduce Motion.

Organise pairs an inbox of downloads and folder names with a before-and-after preview. Show the two locations visually and explain the effect on originals. Keep details behind a disclosure and approval controls in view. Discovery and approval are separate steps.
