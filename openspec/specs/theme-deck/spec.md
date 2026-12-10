# Theme Deck Specification

## Purpose

The fanned hand of theme and wallpaper cards: geometry, arc motion, filtering,
favourites, preview and the apply rules for colour and wallpaper cards. See
[ADR 0005](../../decisions/0005-theme-deck-geometry.md).

## Requirements

### Requirement: Deck presentation

The deck SHALL be a non-activating panel with no native menu tracking. It SHALL
span the usable width of the display under the pointer and rest on that
display's bottom edge. The pointer's screen SHALL be resolved each time the deck
opens, falling back to the main screen when the pointer sits between displays.

#### Scenario: Opening on a second display

- **WHEN** the pointer is on the left display and the user presses `⌘⌥G`
- **THEN** the deck spans that display's usable width and rests on its bottom edge

#### Scenario: Pointer between displays

- **WHEN** the pointer is in the gap between two displays
- **THEN** the deck opens on the main screen

### Requirement: Deck sizing

The deck SHALL take 60% of the usable screen height, never below the 0.35
minimum card scale, with an 88 pt chrome allowance, 24 pt side and bottom
insets. Cards SHALL be 260×368 pt at full scale and the whole hand SHALL fit
inside the canvas at any resolution or orientation.

#### Scenario: Short screen

- **WHEN** the display has little vertical room
- **THEN** the cards scale down together and the hand stays fully visible

#### Scenario: Ultrawide

- **WHEN** the deck opens on a 3440×1440 display
- **THEN** the hand fans wider without exceeding the 34° maximum

### Requirement: Arc fan geometry

The hand SHALL ride a circular arc whose centre is below the deck: the selected
card is the apex, its neighbours descend and tilt by the tangent angle, side
cards are smaller and dimmed, and a short hand SHALL drop so its lowest visible
card rests on the bottom inset. Reach SHALL stay between 2 and 9 visible cards.

#### Scenario: One neighbour

- **WHEN** the selection moves one card right
- **THEN** that card becomes the apex and the previous card descends left

#### Scenario: Short hand

- **WHEN** a filter leaves only three cards
- **THEN** the hand drops to the bottom inset instead of floating mid-deck

### Requirement: Deal-in and motion

Opening the deck SHALL deal the cards in from below with a staggered spring,
and each card SHALL settle on the arc. Reduce Motion SHALL skip the deal and
the fan animation.

#### Scenario: Reduce Motion

- **WHEN** Reduce Motion is on and the deck opens
- **THEN** the hand appears settled with no spring animation

### Requirement: Deck navigation

Left/Right arrows and scroll SHALL flip the selection; typing SHALL filter
within the active mode; Tab SHALL show that mode's favourites; Ctrl+F SHALL
mark the front card as a favourite; Return or Space SHALL apply; Esc SHALL
close. Favourites and filters SHALL stay inside the active mode.

#### Scenario: Filtering colours

- **WHEN** the user types `gruv` in Colors mode
- **THEN** only matching colour cards remain and the wallpaper set is untouched

#### Scenario: Switch mode

- **WHEN** `⌘⌥W` opens the deck
- **THEN** it starts in Wallpapers mode with its own filter and favourites

#### Scenario: Esc

- **WHEN** the user presses Esc on the deck
- **THEN** the deck closes without applying anything

### Requirement: Card preview

`P` or Space SHALL open a full-screen preview of the front card: palette blocks,
all 16 ANSI colours and a live launcher mock for colour cards, and the picture
filling the panel with its palette dots for wallpaper cards. Esc SHALL collapse
the preview back to the fan without applying.

#### Scenario: Previewing a colour card

- **WHEN** the user presses P on a colour card
- **THEN** the preview shows the palette, ANSI slots and launcher mock

### Requirement: Wallpaper cards

Wallpaper cards SHALL come from `[theming] wallpaper_directory` (default
`~/wallpapers`), scanned without recursion. Images SHALL be picture cards;
videos SHALL be browse-only and SHALL refuse to apply. The current desktop
picture SHALL be marked, thumbnails SHALL load only near the selection, and each
visible card's dots SHALL come from its own picture.

#### Scenario: Video card

- **WHEN** the front wallpaper card is a video
- **THEN** the apply path says macOS cannot set a video as the desktop picture

#### Scenario: Empty directory

- **WHEN** `wallpaper_directory` is empty
- **THEN** the deck shows the current desktop card only

#### Scenario: Missing directory

- **WHEN** the configured wallpaper directory does not exist
- **THEN** the deck shows the missing path instead of an empty hand

### Requirement: Applying a wallpaper card

Choosing a picture card SHALL set it on every screen first, record
`source = "wallpaper"` and apply the picked palette variant to Palette itself;
the generated app files SHALL follow only when cross-app theming is enabled.
Every picture card apply SHALL pass through the variant chooser first. The
card's own dots SHALL stay Faithful, and the current-desktop marker SHALL be
unchanged.

#### Scenario: Theming off

- **WHEN** a wallpaper card is applied with cross-app theming off
- **THEN** the desktop picture and Palette change and the status line says the
  other apps were left alone

#### Scenario: Wallpaper source

- **WHEN** a wallpaper card is applied with theming on
- **THEN** the picture, the launcher palette and the generated app files move
  together

### Requirement: Applying a colour card

Applying a colour card SHALL switch the launcher theme, SHALL record the theme
id in `[theme]`, and SHALL regenerate the selected app targets when theming is
on. It SHALL NOT change the desktop picture.

#### Scenario: Apply a color card

- **WHEN** the user presses Return on `catppuccin-latte`
- **THEN** the launcher uses that theme and `[theme]` records its id

### Requirement: Source conflict

While `source = "wallpaper"`, a colour card SHALL be refused with a message
telling the user to set the source back to Theme; the refusal SHALL NOT change
any config.

#### Scenario: Colour card with wallpaper source

- **WHEN** the user presses Return on a colour card while `source = "wallpaper"`
- **THEN** the deck refuses and no theme or generated file changes

### Requirement: Wallpaper thumbnail warm-up

The deck SHALL decode wallpaper thumbnails concurrently, bounded so the app
stays responsive, and SHALL have every visible card's picture ready within one
second on a cold cache for a local wallpaper folder of 4K–8K images.

#### Scenario: Cold open

- **WHEN** the wallpaper deck opens with an empty thumbnail cache and fifteen
  visible cards
- **THEN** all fifteen pictures are ready in under 1 s

#### Scenario: Cards before their picture

- **WHEN** a card's picture has not decoded yet
- **THEN** the card shows its extracted palette background, never an empty
  placeholder icon

#### Scenario: Warm open

- **WHEN** the cache already holds a card's downsample
- **THEN** the card reads the cache and does not decode the original file

### Requirement: Visible refusal for theme cards in wallpaper mode

When `[theming] source = "wallpaper"`, the deck SHALL disable Apply for theme
cards and SHALL keep the reason visible, rather than accepting the key and
showing a transient status.

#### Scenario: Theme card in wallpaper mode

- **WHEN** the Colours deck is open with source wallpaper
- **THEN** Apply is disabled for theme cards and the footer states that the
  wallpaper owns the palette and how to switch

#### Scenario: Wallpaper card

- **WHEN** a wallpaper card is selected in the same mode
- **THEN** Apply stays enabled

#### Scenario: Source changes back

- **WHEN** the source is switched to Theme while the deck is open
- **THEN** Apply becomes enabled for theme cards without reopening the deck

### Requirement: Source toggle in the deck

The deck SHALL offer a `Wallpaper colours | Theme colours` control that flips
`[theming] source`, persists it, and applies the palette that matches, without
closing the deck.

#### Scenario: Switch to wallpaper colours

- **WHEN** the user selects Wallpaper colours in the deck
- **THEN** the source is wallpaper, the desktop palette is extracted and applied,
  and the control shows wallpaper as active

#### Scenario: Switch to theme colours

- **WHEN** the user selects Theme colours
- **THEN** the source is theme, the current theme is applied, and theme cards
  become applicable again

### Requirement: Wallpaper palette chooser

Pressing Apply on a wallpaper card SHALL show a chooser with that picture's
Faithful and Vivid palettes instead of applying immediately. The chooser SHALL
open with Faithful focused for every card and every open. Left/right and Tab
SHALL move between the two palettes, Return SHALL apply the focused one, and
Escape SHALL return to the cards without applying.

#### Scenario: Chooser opens on Faithful

- **WHEN** the user presses Return on a wallpaper card after picking Vivid last
  time
- **THEN** the chooser shows both palettes with Faithful focused

#### Scenario: Keyboard apply

- **WHEN** the chooser is open and the user presses Tab then Return
- **THEN** the Vivid palette is applied and the deck shows the result

#### Scenario: Escape cancels

- **WHEN** the chooser is open and the user presses Escape
- **THEN** the deck returns to the cards and neither the picture nor the palette
  changed
