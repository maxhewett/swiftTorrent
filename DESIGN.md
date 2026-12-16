# swiftTorrent transfer dashboard

## Purpose
Operate a mixed queue from a browser. Make it easy to tell what is moving, what is waiting and which transfer a control affects. Keep poster art specific to the media. With no match, show the type and title on a solid background.

## Layout
The application bar holds identity, connection, search and add. Current download and upload rates sit beside a graph of the last 30 samples. At phone widths, search and the graph each get a full row. The compact header hides traffic. Keep filters, ordering and view selection attached to Transfers.

Use a two-column gallery on phones and a flexible grid on wider screens. Covers are 2:3 with progress and status on the lower edge. The list keeps the same sort, controls and grouped series. Open details in a side sheet with actions per transfer, grouped into seasons. Keep episodes expanded through updates.

## Typography and colour
Use system fonts with tabular figures. Give titles and rates the strongest weight. Keep details quieter and reserve large type for the current rates and heading. The base is midnight (#0a111e), raised surfaces are slate (#131e30) and primary text is #f4f8ff. Sky blue (#81ceff) identifies downloads, torrents and selection. Mint (#6de7c4) identifies uploads and seeding. Amber (#ffbd83) marks Usenet. Pair colours with text or an icon.

## Motion
Move cards between their old and new positions on user-driven changes. Keep controls still while reading. Interpolate traffic curves and progress as data arrives. Give completions brief feedback. Avoid idle animation, suspend polling in hidden tabs and respect both system and browser preferences for reduced motion.
