<sub>REFERENCE&ensp;·&ensp;FEATURE TOUR</sub>

# Feature tour

### An encrypted group messenger, area by area, including the part where it plays NES cartridges.

Everything White Noise Linux does, grouped by area. The [README](../README.md) has the short version; this page keeps the exact keys, limits and link formats.

<picture>
  <source media="(max-width: 600px) and (prefers-color-scheme: dark)" srcset="../assets/docs/features-tour-narrow-dark.svg">
  <source media="(max-width: 600px)" srcset="../assets/docs/features-tour-narrow-light.svg">
  <source media="(prefers-color-scheme: dark)" srcset="../assets/docs/features-tour-dark.svg">
  <img alt="The app's seven areas. Messaging: MLS group chats with NIP-59 invites, replies, edits, polls and math, folders that file chats, Ctrl+K search over local history, an offline send queue and on-device translation, plus Nostr cards and emoji from NIP-30, NIP-34, NIP-51 and NIP-84. Media: albums, video, voice, PDFs, archives, 3D models, and map and call cards, sent over MIP-04. Games: a .nes file gets a Play button, for mappers 0, 1, 2, 3, 4 and 7, with no saves or gamepad. Accounts: several at once, with local nsec keys, NIP-46 remote signers through bunker links, and contacts as CSV or JSON. Look and feel: 35 themes and 5 accents from themes/*.toml, 6 languages at runtime, hover previews and full keyboard navigation. Mobile Linux: one view at a time with bottom navigation and Back, which keeps your draft, long-press actions and Linux ARM64 packages. Privacy and data: one vault and one password for every secret, Lock now without closing the window, OTLP metrics and audit logging off until you opt in, and backups that skip account keys." src="../assets/docs/features-tour-light.svg" width="880">
</picture>

## Messaging

One-to-one and group chats are end-to-end encrypted through Marmot's MLS, with sealed-sender invites over NIP-59. This is the largest area, so it is split by what you are doing.

### Chats, groups and who may change them

- **New chat opens a searchable contact picker.** Choose a contact, or select **New group** to set its name, description, and photo.
- **Set a timer for new chats in Settings > Privacy & storage.** **Default disappearing messages** starts Off and is saved per account on this device. You can override it before creating a group. Changing the default or reopening a chat leaves existing timers unchanged.
- **Choose who to invite before you create the group.** In **Members**, select people from the search results, or paste comma-separated public keys and select **Add**. Review the selected members and remove anyone you don't want to invite. Choose at least one person, then select **Create group**.
- **Only admins change group settings.** Other members can view the settings.
- **See which relays carry a conversation.** Open **Group settings** or **Chat details** to view and copy its configured relay URLs. This list does not show live connection status. Manage account relays separately in **Network**.
- **Only admins promote, demote, or remove members.** Nicknames change your local labels and remain available to other members.
- **Delete a conversation when you're its only member.** In Chat details or Group settings, choose **Delete group**. This removes the conversation and its history from this device. Conversations with other members still offer **Leave**.
- **Unread state is tracked per chat.** It shows up as badges on the rail.
- The chat list shows “Nostr event” for event links. Open the conversation to see the event card.

<details>
<summary><b>What members see, and what developer mode adds</b></summary>

- The rename field starts with the current group name.
- Members who are not admins can view the group's name, description, photo, and current disappearing-message timer. The timer reads in full units, such as "90 days".
- Developer mode shows a clickable MLS badge in chat headers when space allows. Open it to inspect and copy the group ID, or to read the current encryption revision (MLS epoch).

</details>

### Writing, sending and forwarding

- **Messages are Markdown.** Bodies support typeset `$` math blocks, reactions, replies, edits with history, forwarding, and search.
- **Open More actions on a message.** Hover over the message and select **⋯**, or press Tab until the button has focus and press Shift+F10 or Enter. Use Up and Down to choose an action, then Enter to run it. Escape returns focus to the message. Right-click opens the same menu.
- **See who reacted to a message.** Hover over an emoji chip or focus it with Tab to preview the names and avatars of people who sent that emoji. For the full list, open **More actions** on the message and choose **View reactions**, or press Enter on a focused chip. Clicking a chip toggles your reaction.
- **A thread stays readable when you can't reply.** You can reply to a parent outside the visible page if this device still has it and can place the reply in the thread. If not, the existing replies and your draft stay in place.
- **Enter sends on desktop by default.** Shift+Enter starts a new line. To make Enter start a new line, turn on **Use Enter for new lines** under **Settings > Chats > Composer**. With that setting on, press Ctrl+Enter (Cmd+Enter on macOS) to send or save an edit. You can also click **Send** or click the checkmark to save an edit.
- **Type `/` in an empty draft to open commands.** Keep typing to filter. Use the arrow keys and Enter or Tab, or click a command. Escape closes the menu without changing your draft. `/shrug` inserts a shrug without sending it.
- **Share a Nostr profile.** Type `/person` in an empty draft. Click a saved contact or use Up and Down, then Enter. Review the profile in your draft before sending. Recipients can select it to open the profile.
- **Choose what appears beside your draft.** Open **+ > Customize composer** or go to **Settings > Chats** and select **Customize** under **Composer**. Drag shortcuts in the preview to reorder them, or drag between **Left**, **Right**, and **+ menu**. Select a shortcut for placement and reorder buttons.
- **Queued messages retry automatically.** After eight failed attempts or a permanent error, the message waits for you to retry, even after you restart the app. Click **Retry** or press Tab to focus it, then Enter or Space.
- **Write polls in the composer.** Type `/poll` or pick it from the command menu. Add a question and at least two options, then click the paper plane. Before sending, Escape or × returns you to your message draft. Chat search hides the poll form without discarding it.
- **Forwards show their progress until they finish.** A status strip names the destination through preparation and sending, even if you switch chats.

<details>
<summary><b>Composer, poll and forward details</b></summary>

- **Automatic** puts shortcuts beside short drafts when they fit. **Always expanded** keeps the toolbar on its own line. GM and the voice microphone hide while your draft has text. When the draft is empty, the microphone follows your placement setting.
- Press Ctrl+V to paste into the draft. Pasting a file or image adds it as an attachment.
- If you're replying to a message when you send a poll, the poll quotes that message.
- Polls start in single-choice mode and close after seven days by default. Choose multiple choice or change the duration to one day, three days, or no deadline.
- The Forward picker shows the message's first line, or its first attachment's filename, above the destination filter.
- Forwarded attachments download and prepare in the background.
- Failed forwards can be retried from the destination chat.
- A confirmation names the destination after every part succeeds. A partial or cancelled forward does not report full success.

</details>

### How messages and links render

- **Single newlines survive.** Markdown bodies keep them.
- **Links keep their labels and destinations.** HTTP(S) links show their URL on hover, and opening one goes through the external-link guard.
- **Long messages fold after 6 lines.** Settings > Appearance sets the message line limit for messages and event cards; 0 shows them in full without Read more.
- **Chat-list previews show reading text.** Markdown markup is left out.
- **Agent updates stay in the conversation.** An update replaces the text on the same row. Agent controls do not appear as messages.

Unsupported Nostr events sent into a chat show their kind, title, and a short
description when available. Video events are labeled as such. Standard media
tags can supply duration, dimensions, format, and the host name. The card does
not load links or media.

Choose **View event data** to see the sender, content, and tags. Unrecognized
tags keep their original names and values. **Copy JSON** includes the original
content and tags without shortening them.

<details>
<summary><b>The external-link guard, for addresses longer than the dialog</b></summary>

Long addresses in the guard scroll horizontally without breaking path words. Scroll over the address to read it in full.

</details>

### Cards for Nostr event links

Linked Nostr events render as cards instead of raw identifiers. Cards with an Open in client button use your configured Nostr web client.

Links to unsupported event kinds use the same summary and **View event data**
inspector as unsupported events sent directly to a chat. **Copy JSON** on a
linked event copies the event object returned by the relay.

| You paste or link | What you get |
| --- | --- |
| A `note`, `nevent`, or `naddr` link from Ditto, Primal, Snort, noStrudel, Committish, gitworkshop, or NostrHub | The same event card as a `nostr:` reference, even when the link is in a sentence |
| `https://njump.me/<reference>` or `http://njump.me/<reference>` | The same as a `nostr:` reference: profile chips for `npub`/`nprofile`, event cards for `note`/`nevent`/`naddr` |
| Oota ocarina song (kind 1853) | On desktop Linux, the card shows the fingerings on a five-line staff and highlights each note as it plays. |
| Highlight (kind 9802, NIP-84) | The selected passage in large type, quieter context, avatar bylines, compact source tiles |
| Pull request (kind 1618) or Git issue (kind 1621, NIP-34) | Its own icon and label, a bold subject when present, author and timestamp lines, a Markdown description |
| Git patch (kind 1617, NIP-34) | Mail subject, author, repository, revision or series marker, file/addition/deletion counts, and the diff |

<details>
<summary><b>Highlight, issue and patch cards in detail</b></summary>

Highlights:

- Cards start with the highlighter's byline, without a kind label.
- Source tiles identify the domain, event, or structured source.
- Source links and the full-width Open in client button use the external-link guard.
- Read more expands the quotation, context, and commentary together.
- Media-only highlights retain their source tiles.

Pull requests and Git issues:

- The author and the timestamp sit on separate lines.
- Long subjects wrap to three lines with an ellipsis.
- A full-width Open in client button uses your configured Nostr web client.

Git patches:

- The diff preserves code as literal monospace text, with tinted additions and deletions.
- Read more expands the description and diff.
- Inline diffs stop at 1,000 wrapped rows; the complete patch is available through Open in client.
- Cover letters show their subject and description without invented change counts.

</details>

### Timestamps that read in your timezone

- Select the composer clock or type `/time` to open the picker inside the composer. By default, it inserts both the absolute and relative forms for the same instant.
- **Markdown timestamps localize themselves.** A token such as `<t:1791280800:F>` displays in your current timezone with a clock icon.
- A timestamp sent on its own appears as a card. So does an absolute timestamp followed by the same instant in relative form, such as `<t:1795451400:S> (<t:1795451400:R>)`.
- **Hovering shows the source.** You see the absolute local date and time and the timestamp markup.
- **Day dividers say Today.** They follow the current local day and update at midnight.
- **The chat list counts back from today.** It shows the time for today, Yesterday, then the date.

<details>
<summary><b>Timestamp styles, and what follows your date settings</b></summary>

- Styles `t`, `T`, `d`, `D`, `f`, `F`, `s`, `S`, and `R` cover time, date, combined, and live relative labels. Omitting the style selects `f`.
- Absolute labels follow your Date format and Time format settings and the app language, like the rest of the app's dates.
- Invalid tokens stay literal, and unsupported dates remain readable tokens.
- Changing the Date format, Time format or language updates every visible date at once, including the open chat.

</details>

### Search and export

- **Ctrl+K searches literal text in locally stored history.** Archived chats are included; unsynced messages are not searched.
- **Filters narrow it down.** Filter by chat, sender, local date range, or attachment type, and use More results to page through matches.
- **Export chat** saves the loaded window as HTML or Markdown from the members panel.
- **Export attachments** saves cached files from the whole chat to a folder you choose.
- **Settings > Privacy & storage > Export all chats** writes local history, including archived chats, into a new folder with one Markdown transcript and cached attachments per chat.

<details>
<summary><b>Date ranges, result handling and HTML export</b></summary>

Search:

- Search all chats takes start and end days in your local calendar, written the way the app shows dates (`Jun 12`, `12 Jun 2026` or `2026-06-12`). Without a year, the current one is used.
- Results are dated the way the chat's day dividers are.
- Opening a result returns to Chats and loads older history when needed.
- Closing search preserves its query and results; switching accounts clears them.

Export:

- HTML prepares embedded images in the background and shows image progress before opening the save dialog.
- Unavailable images appear as notes in the transcript.
- Folder exports are unencrypted. They never download missing files or include account keys. Attachments that aren't cached or can't be verified are counted as skipped. Pending and departed chats export text only.
- Duplicate filenames get a number. Existing files are never replaced. Switching accounts stops the export but leaves completed files in place.

</details>

### Emoji, standard and custom

- **Emoji search accepts names and shortcodes.** `100` finds hundred points and `thumbsup` finds thumbs up, with or without surrounding colons.
- **Marmot emoji have their own category.** Select **Marmot** next to **Custom emoji** in the picker.
- **React from the composer.** Send `+:thumbsup:` on its own to react to the latest message in the chat or thread. If you're replying, the reaction goes to the message you're replying to.
  Type `+:` and the first few letters of a shortcode to find an emoji. Pick one, then send.
  If you're viewing older history, jump to the latest message first or reply to the message you want to react to.
- **Thirteen custom emoji are built in.** `:marmot:` is the pixel face, `:marmot_classic:` is the classic marmot, and `:wn:` is the White Noise logo. The expressions are `:marmot_wave:`, `:marmot_yes:`, `:marmot_laugh:`, `:marmot_love:`, `:marmot_party:`, `:marmot_fire:`, `:marmot_wow:`, `:marmot_smirk:`, `:marmot_cry:`, and `:marmot_angry:`. They appear in picker search, reactions, and inline text. Messages and reactions send the bundled PNG bytes unchanged, matching iOS. Imported sets cannot replace built-in shortcodes.
- **Recent emoji survive restarts.** The picker keeps your eight most recent choices, newest first.
- **Custom emoji sets come from Nostr.** Under **Settings > Chats > Custom emoji**, you can browse recent [NIP-51 kind-30030 emoji sets](https://github.com/nostr-protocol/nips/blob/master/51.md) from your event-fetch relays.
- **Custom `:shortcode:` emoji use NIP-30.** The image goes out as an encrypted attachment, not a public link.
  If a shortcode is installed or built in, the app draws the local image instead of the received copy.
  A single custom emoji sent on its own appears larger in the chat.
  In a Markdown link label, `:marmot:` stays text and wraps like the rest of the label.

<details>
<summary><b>Browsing and importing emoji sets</b></summary>

- Sets from your contacts come first, with A-Z ordering within each group and a saved Contacts only filter.
- Sets with no valid emoji stay hidden.
- Each row shows artwork and an author mention chip.
- Search by title, author, or shortcode, then open a set to preview it. Previews appear as each download finishes.
- To open a specific set, paste its `naddr` into the search field and choose Refresh. The lookup uses its relay hints before your event-fetch relays and opens the matching set's preview.
- Import the whole set, or use the + button beside one emoji.
- Imported emoji keep their set title and verified author after a restart.
- In **Uploaded emoji**, shortcodes appear first. Thumbnails load as you scroll them into view.
- Imports preserve existing shortcodes and report skipped entries and failed downloads.
- Browsing previews and importing contact HTTPS image hosts. PNG, JPEG, GIF, and WebP are supported when the image decoder accepts them.

</details>

<details>
<summary><b>How a custom emoji travels inside an encrypted group</b></summary>

- The message carries an `["emoji", shortcode, url]` tag pointing at that attachment's Blossom URL.
- Reactions work the same way: a `:shortcode:` reaction carries its own `imeta` and emoji tag.
- Forwards keep the tags.
- MDK's `marmot_send_tagged_media` and `marmot_react_with_media` send them. MDK keeps the media key for reaction images the way it does for chat media.

</details>

### Translation on your device

Native Linux builds translate messages and audio transcriptions locally with [TranslateGemma 4B](https://huggingface.co/mradermacher/translategemma-4b-it-GGUF). The model download uses about 2.5 GB. Once downloaded, translations work offline.

1. Enable it in **Settings > Language & speech > Message translation**.
2. Choose the target language.
3. Use Translate in a message's context menu. For audio, finish a transcription and use Translate below its expanded text.

Use **Download** in Message translation to get the model in advance, or let the first translation download it. **Remove** frees the disk space. The next translation downloads the files again.

Enabling it accepts the [Gemma terms](https://ai.google.dev/gemma/terms) and [prohibited use policy](https://ai.google.dev/gemma/prohibited_use_policy).

<details>
<summary><b>Automatic translation, source detection and limits</b></summary>

- Show original and Show translation switch the displayed text without changing the stored message or original transcription.
- Automatic translation processes received messages and expanded, completed audio transcriptions as you read them. It does not start transcription.
- Source detection runs locally with fastText. If it cannot identify the language, choose the source in settings.
- Results stay in session memory and are discarded when you change chats, accounts, or language settings.
- Messages beyond the model's input or output token limits fail rather than return a truncated translation.

</details>

### Folders that file chats themselves

Folder filters can overlap: a chat can match more than one folder. In the grouped view, each chat appears in the first matching custom folder unless you move it by hand.

<picture>
  <source media="(max-width: 600px) and (prefers-color-scheme: dark)" srcset="../assets/docs/features-rules-narrow-dark.svg">
  <source media="(max-width: 600px)" srcset="../assets/docs/features-rules-narrow-light.svg">
  <source media="(prefers-color-scheme: dark)" srcset="../assets/docs/features-rules-dark.svg">
  <img alt="How folder rules file one chat. The chat, Marmot meetup, has 6 people including you, unread messages and no draft. A chat moved by hand stays in that folder and skips the rules; Follow folder rules in the move dialog hands it back. Otherwise the folders are checked in order. Folder 1, Work, matches all of its rules: name includes standup fails and fewer than 10 people holds, so Work does not match. Folder 2, Busy, matches any one rule: more than 5 people holds and has a draft fails, so the chat files under Busy. Folder 3, Friends, comes later in order and is not checked. Unfiled takes a chat when no folder matches." src="../assets/docs/features-rules-light.svg" width="880">
</picture>

Each folder and nested rule group can match all of its children or any one of them. **Exclude** reverses a rule or group's result inside its parent. For example, use **Match all rules** for unread messages and **Exclude** a draft, then add a **Match any rule** group for the titles Studio and Workshop. Empty rule groups are not saved.

| Rule | Matches a chat that |
| --- | --- |
| Name includes | Has a word in its name |
| Has member | Has a member with this npub |
| Fewer than, More than | Has fewer or more than N people, you included |
| Has unread messages | Has unread messages |
| Has a draft | Has unsent composer text saved |
| Has unread mentions of you | Has an unread message that directly mentions your account |
| Has pending sends | Has a message queued, sending, or waiting to retry |
| Is a direct chat, Is a group chat | Has the selected conversation type |
| Is accepted | Was started or accepted by you |
| Is muted | Has notifications set to **Nothing** |
| Is pinned | Is pinned in your chat list |
| Is archived | Is in Archive |

Archive is a separate tab. Choose **Archive** in a chat's menu to move it there.
Select **Undo** to bring it back, or open **Archive** and choose **Restore** later.
You can include archived chats in a custom folder; there is no default Archived folder.

- **Hand placement wins over rules.** Choosing "Follow folder rules" in the move dialog hands the chat back to the rules.
- **Deleting a folder asks first.** This applies from both Settings and its context menu; only the folder is removed and its chats stay in your chat list.
- **Settings > Folders** lists each folder and its chat count. Select a folder to edit it, drag its handle to reorder it, or select **+** to create one. **Restore default folders** brings back missing Chats, Unread, and Groups folders without changing the ones you kept.

<details>
<summary><b>Included chats, sidebar modes, and when member lists are read</b></summary>

- Use **Included chats** in the folder editor to add chats by hand or remove chats that match a rule. Open **Advanced rules** to match on group size or membership, combine rule groups, or set exclusions.
- Open **Appearance and sorting** to set a description, icon, color, or chat order. Sort by most recent activity, name A to Z, or unread first. Pins keep their existing order at the top. Equal titles and chats with the same unread state stay in recent-activity order.
- Folder filters follow the order in **Settings > Folders**. When no filter is selected, Grouped mode gathers chats under custom folders and hides empty sections.
- Member rules read each group's member list on every chat-list refresh, and only while such a rule exists.

</details>

## Media

Attachments travel over Marmot's encrypted MIP-04 path. Profile pictures are the one deliberate exception: they go out publicly via Blossom.

### Attachments and previews

- **Drag files into the open chat to stage them.** Files prepare in the background, with image thumbnails when available.
- **Most files open in place.** Image albums, inline video (libmpv), voice messages, and a preview modal cover the common formats.
- **A single image or GIF shows whole.** It appears at its own size, scaled down to fit 550×350 when larger. Small ones are never enlarged.
- **Several share an album.** Images, GIFs, and videos in one message fill a grid above its other attachments, each cropped around its center. Click an image to see all of it.
- **Browse and preview from Group Files.** Scroll through the attachment grid, or narrow it by file type or sender at the top. Click a card to preview it, or use its download icon to save it. Files without a preview can still be saved.
- **Stickers have their own guide.** [Personal stickers and Sonar sticker packs](stickers.md) come from MDK and sync across your devices, with pack previews from received stickers.
- **Audio can be transcribed locally.** Enable **Speech to text** in **Settings > Language & speech**, then select **Transcribe** on an audio card.

| The preview modal reads | Through |
| --- | --- |
| PDFs | poppler |
| Archives | libarchive |
| STL, OBJ, FBX, GLB and G-code models | A 3D view you can orbit |
| Source files | Syntax highlighting |

<details>
<summary><b>Staging, PDF fullscreen, M4A and SVG files, and GLB limits</b></summary>

Staging:

- Remove unwanted files with the × on each chip. Press Enter when preparation finishes to send.
- Drops outside the conversation or over a modal do not attach files.

PDFs:

- PDFs have fullscreen controls on attachment tiles and in previews.
- The fullscreen modal fills the app window without changing desktop fullscreen.
- Pages fit the window and render at its pixel density, with previous/next controls.
- Exit fullscreen returns to the preview; Escape closes it.

M4A files use the audio card and its Transcribe button, including attachments labeled `video/mp4` by another client.

SVG attachments show as images in the album. Open one in the lightbox to see it larger or choose **Copy image** to copy it as a PNG. The drawing never runs scripts or loads anything outside the file: images embedded as `data:` URLs draw, while links to other files or addresses are left out. Text uses the bundled Liberation faces, so a font the drawing names falls back to them, and characters they lack (Chinese, Japanese or Korean, for example) do not draw.

GLB attachments open as static 3D scenes with orbit, zoom, and the model inspector:

- The viewer reads node transforms, material factors, and embedded PNG/JPEG textures on UV0.
- GLB animation, skinning, morph targets, vertex colors, and Draco/meshopt compression are not supported.
- External resources are never fetched; translucent materials use alpha cutouts.

</details>

### Image links, YouTube, maps and call cards

- **Direct image links show inline.** JPG, PNG, GIF, and WebP links show the image above its clickable URL.
- **YouTube links open in your browser.** The same external-link settings apply as for other websites.
- **Map links become an OpenStreetMap card.** Android location shares and pasted map links get a card you can pan and zoom.
- **Call links become a call card.** Signal call links and Jitsi Meet room links show a join button and a line saying the call runs outside White Noise.
- **Link previews are off by default.** Turn them on in **Settings > Connection > Link previews** to load previews in accepted chats. If you used an older version, turn previews on again to keep using them.
- Pending invitations show text without loading photos, attachments, or link previews. The preview setting does not control attachment downloads in accepted chats.

Some cards contact third parties. This is who learns what:

| Who is contacted | What they learn |
| --- | --- |
| The link preview host | Your IP address |
| tile.openstreetmap.org | Which map tiles you load |
| Nominatim, for place names | Coordinates, rounded to three decimals |
| Your Open in map site | The location |
| A Jitsi host other than meet.jit.si | One request for `external_api.js` |
| YouTube, after you choose Play | Your IP address and the video ID |

<details>
<summary><b>Image grids and lightbox</b></summary>

- Messages ending with two or more standalone image links show them as one grid.
- Four portrait images use two rows of two, for both links and attachments.
- Click a grid image to browse the loaded images in the lightbox.

</details>

<details>
<summary><b>Which map links get a card, and where tiles are kept</b></summary>

- Locations shared from the Android app (`Location: https://maps.google.com/maps?q=<lat>,<lon>`) show an OpenStreetMap card in place of the Google link.
- Pasted OpenStreetMap, Kagi Maps, Apple Maps, and Google Maps links that name a point or a map view get the same card, opened at the link's zoom: markers, place pages, search pages, and plain map views. Examples: `https://www.openstreetmap.org/?mlat=0&mlon=0#map=12/0/0`, `https://kagi.com/maps/#14.58/0/0`, or a Google `/maps/place/…/@lat,lon,17z` link.
- Google's country domains such as google.it are not recognized.
- Drag the map to pan, scroll or use the zoom buttons to zoom, and Recenter to return to the pin.
- The card names the town and country and offers Copy coordinates and an Open in link.
- Under **Settings > Connection > Location maps**, use **Open locations in** to pick OpenStreetMap (the default), Apple Maps, Kagi Maps, or Google Maps. The map on the card always comes from OpenStreetMap.
- The first card asks before loading anything. Change your answer under **Location maps**. Turning off link previews hides the cards.
- Tiles are cached in the encrypted media cache under keyed file names, up to 1 GB with the oldest fetches removed first, and are fetched again after a week.

</details>

<details>
<summary><b>How a Jitsi server proves it is one</b></summary>

- Signal call links look like `https://signal.link/call/#key=…`. Each call card is styled after its app.
- meet.jit.si rooms are recognized from the URL.
- For any other host, a one-segment room link (`https://meet.example.org/Standup`) prompts one request to `https://<host>/external_api.js`, the script every Jitsi Meet server publishes. Hosts that serve it get the card, and the answer is kept until the app restarts.
- Clicking goes through the external-link guard like any other link.
- If Signal Desktop or the Jitsi Meet desktop app is registered for `sgnl://` or `jitsi-meet://`, the call opens there directly; otherwise it opens in your browser.
- Turning off link previews shows plain URLs and stops the Jitsi host requests.

</details>

### Sending a location

1. Use the pin button beside the composer.
2. Drag or zoom the map to choose a point, or choose Use current location.
3. Review the pin, then choose Send location.

White Noise asks the Linux desktop portal for your location. If the portal service is missing, White Noise asks GeoClue directly, which may not show a permission prompt. If the portal refuses access or no location is available, pick a point manually. Sending keeps your composer draft and staged attachments and uses Android's location message format.

## Games

A `.nes` attachment, or an archive holding nothing but one `.nes` file, shows a cartridge tile with a Play button. The game runs in a modal.

| Key | NES button |
| --- | --- |
| Arrow keys | Move |
| X | A |
| Z | B |
| Enter | Start |
| Shift | Select |
| Escape | Closes the game |

Supported boards are mappers 0, 1, 2, 3, 4 and 7 (NROM, MMC1, UxROM, CNROM, MMC3, AxROM). There are no battery saves, save states or gamepad input.

## Identity & accounts

Accounts hold Nostr keys, either local or in a remote signer, and several can run at once.

- **Local nsec keys and NIP-46 remote signers sit side by side.** Connected accounts receive messages in the background.
- **The app opens on the account you used last.** For a remote-signer account it starts on a local one and switches once the signer connects.
- **Remote signers pair by link.** Connect with a `bunker://` link, or scan or copy a `nostrconnect://` pairing link.
- **People lists the people you follow.** Starting a chat does not add someone to People.
- **Your profile is public.** The optional Verified address field holds a Nostr identifier (NIP-05), not your email address.

<details>
<summary><b>Signers, removal, profiles and contacts in detail</b></summary>

Remote signers:

- Connecting starts with a permission review: the event kinds and NIP-44 operations the app asks your signer for. Allow and connect approves them.
- A signer connected before this review existed asks for the same approval once, from the status strip.
- Approve requests in your signer. Pending operations show their status and approval links.

Removing an account:

- The trash button on an account row (the Accounts switcher or the Profile page) removes that account from this device after you confirm.
- Its keys and local chats are deleted. Its groups are not notified, so other members still see it.

People and profiles:

- Private local-only nicknames, an archive, and npub QR codes are also available.
- Profile popups have a Message button. It opens your existing DM, including an archived DM without restoring it, or creates a new DM if none is reusable.
- **Publish text changes** makes your display name, About, Verified address, and Lightning address public. To publish with the keyboard, Tab to the button and press Enter or Space.
- **Upload and publish picture** uploads your previewed picture to public Blossom storage and publishes it to your profile. **Cancel text edit** discards only the text draft. It does not undo a picture upload or publication.
- Discovery and automatic copies of public profiles and relay lists use `purplepag.es`, `relay.vertexlab.io`, `relay.ditto.pub`, `relay.primal.net`, and `relay.cyberguy.fyi`. Your account's write relays are unchanged.
- Empty display name, about, and Lightning inputs show a muted "Not set" hint. Empty profile summary values also say "Not set".
- Profiles without a loaded name show a deterministic adjective and animal, such as "Magnetic Panda", derived from their public key. Published names replace it when loaded; local nicknames take precedence. The npub remains visible on profile cards.

Contacts:

- Import and export contacts as CSV or JSON from the contacts rail.
- Imports skip existing contacts and duplicate npubs, restore private nicknames and blocked state, and report added, skipped, and failed records.
- Open a contact and choose **Edit private note and photo**. Clear the note or choose **Remove private photo**, then save. Removing a photo restores the published picture or the default avatar.
- White Noise encrypts these details on this device for the active account. It does not include them in contact exports or backups, or publish them to Nostr. Signing out removes them for that account.
- Published profile names still come from Nostr.

</details>

### Linked devices

Sign in with the same profile on both devices. On the new device, open
**Settings > Account & devices > Linked devices** and choose **Link to another device**. On the existing
device, find the request above **Your devices**. Confirm on both devices only
if all seven numbered emoji match.
If the request hasn't appeared, open **Add a new device** on the existing
device and choose **Check now**.

On the existing device, **Add to all chats** and **Bring chat history** start
on. You can turn either off before approving the link. Only eligible chats
are added. After linking, choose **Open chats** to see what's available.
Earlier messages can still be arriving in chats you can open. Each chat
shows its own history progress and marks where imported history ends.
Messages sent from your other device still appear as yours, without this
device's delivery ticks.

Select a row under **Your devices** to see its settings or rename or remove
it. Open an entry under **Sign-ins** to review it. If it was you but you want
to keep the device separate, choose **This was me, don't link**. Only this
installation remembers the answer. It does not link the device or change
what other devices see.

If **Linked devices** shows a count of chats that can't add linked devices,
choose **Review chats** to see what's blocking each chat. Selecting a chat
opens its settings without changing them.

Open a chat's details and look for **Linked devices**. The card shows whether
linked devices are on or why you can't turn them on. If you're an admin,
**Members to check** names the members whose devices block the upgrade and
shows what needs attention for each one. The list is hidden while the app
rechecks a changed roster. If you see **Linked devices are ready**, choose
**Turn on linked devices** to let members' linked devices join without an
admin. That change can't be undone.
If the chat is still catching up, wait before trying again.

New chats negotiate support from the KeyPackages used to invite members.
Updating an app doesn't change capabilities already recorded in a chat.
White Noise for Linux queues the in-chat update as soon as it detects
stale capabilities. Keep the updated apps online so the chat can sync.
Devices stagger their updates so they don't all change the chat at once.
An admin can turn on linked devices after every device reports support.

### Setup prompts for AI agents

**Settings > Advanced > AI agents** offers setup prompts for Hermes, OpenClaw, OpenCode, Codex, and Claude Code. White Noise does not install anything or share your private key.

1. Review and copy a prompt containing your active account's full public npub. Copy prompt is the main action.
2. Paste it into an agent you run and trust.

Each setup card also has a secondary Copy public key button and links to connector documentation. Escape from a setup card returns to the connector list.

## Look & feel

Thirty-five bundled themes and five accent colors, all data-driven from `themes/*.toml`. Drop your own pack in the data dir.

- **Hovering a theme tile previews it.** Leaving the tile or pressing Escape restores your theme; clicking saves the choice.
- **Six languages switch at runtime.** English, Italian, German, Japanese, Korean, and Finnish cover search dialogs, theme notifications, and confirmation errors too.
- **The keyboard reaches everything.** Native desktop notifications, a command palette, and full keyboard navigation are built in.
- **The conversation can sit in a column.** Settings > Appearance > Center the conversation keeps the timeline and composer at most 720px wide.
- **Reduce motion hides animated backdrops.** Synth, dust, scan, and wave backdrops go, including the vault gate's synth backdrop; static decorations remain visible.

On large windows, Settings opens in a dialog over your current view. On smaller windows, it fills the window. Select **Close** or **Back to White Noise** to return to the view you left, including an open conversation and its draft.

When the sidebar is visible, search results replace the category list without closing the current page. Choose a result to jump to its control without changing the setting. On narrow windows, **All settings** returns to the category list.

In **Appearance**, the sample conversation reflects your theme and message text size. **Interface zoom** scales the whole app.
**Crop circle shape** sets generated user and group avatars to **Circle**, **Rounded**, or **Square**.

In **Account & devices**, use **Copy** to copy your full public key without displaying it. **Show key** displays it on the page.

In **Help & about**, select **Reach out to support** to open a private chat with White Noise support.

Under **Notifications**, turning off desktop alerts disables their sound, preview, and test controls without resetting them. **Message tones** controls the sounds inside White Noise separately.

Each chat has its own notification choice for each account, under **Notifications** in **Chat settings** or **Group settings**:

| Choice | Ordinary message | Message that mentions you |
| --- | --- | --- |
| All messages | Alerts | Alerts |
| Only mentions | Stays quiet | Alerts |
| Nothing | Stays quiet | Stays quiet |

**Nothing** mutes the chat, and the mute also applies on your linked devices. A chat muted on a linked device shows **Nothing** here. **All messages** and **Only mentions** apply on this device, and both unmute the chat.

From a chat's menu, choose **Mute** for 1 hour, 8 hours, until tomorrow (local midnight), or until you unmute. When a timed mute ends, even if you choose **Unmute** early, the previous alert choice resumes. Unmuting an indefinite mute selects **All messages**.

New chats start at **All messages**. Chats muted on this device before this choice existed start at **Nothing**. The choice only affects desktop alerts; unread counts stay the same.

Some themes change more than colors:

| Theme | What it changes |
| --- | --- |
| AMOLED | Black and white, 25% color saturation |
| Film Noir | Moving film grain over the whole view |
| Royale, Royale Dark | XP Royale's blue chrome |
| Chalkboard, Crayon | Kalam lettering at 125%, sketched avatars |
| Terminal | A fixed green accent |
| Sidecar collection | All 21 themes from [dmnyc's Sidecar](https://github.com/dmnyc/sidecar) |

<details>
<summary><b>Theme packs, accents and button text</b></summary>

- Each pack defines its accent labels with `accent-name-1` through `accent-name-5`, matching the order of `accent-base`.
- The theme editor labels accent names separately from accent colors and preserves both.
- Button text derives separately for each accent color using sRGB contrast. Custom packs can set `on-accent` to override the text color for all five accents.

</details>

<details>
<summary><b>The Appearance page, gallery and theme quirks</b></summary>

- **Interface zoom** changes the whole app. **Message text size** changes only message bodies and the composer.
- **Interface density** adjusts chat list row heights and message spacing without changing zoom or text size. Choose Compact, Standard (the default), or Comfortable.
- **Browse themes** opens the full gallery. Its sample conversation uses fictional messages and has no working controls.

Centered conversation:

- Settings search accepts both "center" and "centre".
- Narrower windows use the available width; turning it off restores full width.

Theme gallery:

- The gallery has separate Dark and Light views and collection headings. Collection headings have no links.
- Settings search finds **Browse themes** by the name of any loaded theme, including custom packs. Following the result does not change your theme.
- Selecting a Sidecar theme shows its source credit on the page and the selected tile.
- On DinOS, **System** follows the current Din theme, including custom and
  profile colors. It appears at the top of both the Dark and Light galleries.
  White Noise checks Din's native app palette once a second while open.
  The sidebar, chat cards, status bar, and tooltips use their matching
  text colors. White Noise keeps its own fonts, layout, and wallpaper.
  Until a palette arrives, System follows the desktop's light or dark
  preference when available. Later read errors leave the last palette in place.
  If Din creates the `gtk-4.0` directory after the Flatpak starts, restart White
  Noise so Flatpak can mount it.
- **Reduce motion** and **Increase contrast** follow Din's desktop settings by
  default, even with a different theme selected. Choose **On** or **Off**
  in Appearance to override either setting.

Theme quirks:

- AMOLED uses black and white theme colors and hides its accent chooser. Its whole-view pass reduces color saturation to 25%, including avatars, emoji, and media.
- Film Noir's grain is visible and moving, and covers photos and video. Reduce motion freezes the grain; the filter adds no contrast or vignette.
- Royale and Royale Dark pair the blue chrome with pearl or charcoal surfaces and bevelled controls.
- Terminal hides its accent chooser.
- Chalkboard and Crayon use bundled Kalam lettering, textured surfaces, and fixed rough strokes.
- The Hand-drawn filter toggle in Appearance turns the material effect off without changing the palette or lettering size. This filter preference is shared by both themes.
- Chalkboard erases the photo to reveal its identity fingerprint on avatar hover, then redraws the photo when the pointer leaves. Other themes keep the swivel reveal.

Chat transitions follow the conversation, not its position in the list. New messages can reorder the list without sliding the open chat.

</details>

## Mobile Linux

Narrow windows show one view at a time, with full-width chat and contact lists. Linux ARM64 packages use the same interface (see [Install](install.md)).

- **Bottom navigation switches pages.** Back returns from a conversation and keeps your draft and staged attachments.
- **Touch replaces the pointer.** Tap or long-press a message for its actions, and long-press a chat for its row menu.
- **The conversation header holds the rest.** Back, search, and a menu with files, mentions, settings and members.
- **Typing waits for you.** Tap the composer to activate platform text input; opening a conversation does not raise the on-screen keyboard.

<details>
<summary><b>Rotation, scrolling, short screens and the keyboard</b></summary>

- Settings, forms, dialogs and media controls reflow or scroll to fit the window.
- The Chats menu holds Lock now and the command palette.
- The status bar appears only while you are offline or connecting.
- Rotating a phone keeps the text size; landscape gains room and the navigation drops its labels.
- Drag overflowing toolbars and choice rows sideways and page content vertically.
- Reduce motion keeps direct finger scrolling but disables the fling.
- In short, single-pane chats, the bottom navigation and status readout hide to leave more room for messages. Back returns to the chat list and restores navigation. Progress and error banners stay visible.
- The automatic composer keeps short drafts on one line when they fit. On short screens, extra shortcuts move into **More tools** to make room.
- The compositor supplies the on-screen keyboard through SDL's platform text-input support.

</details>

## Privacy & data

- **One password-encrypted vault holds every secret.** The [security model](security.md) explains it.
- **Lock now closes the runtime without closing the window.** It clears the vault key and session state and returns to the password gate. If the card does not fit, scroll inside it to reach **Unlock**. Use your vault password to reconnect.
- **Backups cover settings, drafts, custom emoji, and themes.** Create or import an encrypted backup in **Settings > Privacy & storage**. Backups do not include account keys or message history.
- **Metrics and audit logs are opt-in.** To send metrics, turn on **Share usage and diagnostics** in **Settings > Privacy & storage**. To record audit logs on this device, turn on **Audit logs** in **Settings > Advanced**.

Lock now lives in the status bar (the Chats menu on phones) and in the command palette.

### Window privacy

**Settings > Privacy & storage > Hide content when the window loses focus**
is off by default. Turn it on to blank the window on its next redraw after
the desktop reports lost keyboard focus. Returning focus reveals the window
without a password. Use **Lock now** before stepping away. Notification
banners and the unread count in the window title are separate.

| Desktop feature | What the setting covers |
| --- | --- |
| App-switcher previews | Live thumbnails that update after the redraw show a blank window. A switcher that keeps focus, takes an earlier snapshot or caches a minimized or hidden window can still show chats. |
| Still screenshots | Not blocked. A screenshot can include anything visible at capture time. |
| Screen sharing | Not blocked. Switching back to White Noise can show the conversation to viewers. |
| Recording | Not blocked. Earlier frames remain in the recording and focused frames can be recorded. |

## Third-party marks

The AI agent icons identify third-party products, not endorsements. Hermes artwork comes from [NousResearch/hermes-agent](https://github.com/NousResearch/hermes-agent), OpenClaw's mark from [openclaw.ai](https://openclaw.ai), and OpenCode's mark from its [brand assets](https://opencode.ai/brand); their MIT license notices are included in `app/assets/agents/`. Codex uses the OpenAI Blossom from [OpenAI's brand assets](https://openai.com/brand/), and Claude Code uses the Claude mark from its [official documentation](https://code.claude.com/docs/en/overview). Those marks remain the property of OpenAI and Anthropic and are subject to their trademark rules.

<sub>[Back to the README](../README.md#further-reading)</sub>
