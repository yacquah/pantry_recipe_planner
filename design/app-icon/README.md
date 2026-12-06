# App icon

The source for the app icon: a solid basket with an orange plus, in three
versions iOS picks between — `icon-light.svg` (the default), `icon-dark.svg`
(dark home screens) and `icon-tinted.svg` (tinted home screens, which iOS
recolours, so it is grayscale).

Every shape is drawn by hand. SF Symbols' licence does not allow them in app
icons, so the basket is not the Pantry tab's symbol, only drawn to match it.

The basket is scaled 1.25× and placed on its **optical** centre, not its
geometric one: the handle is a thin stroke round empty space and the body is
solid, so a basket with equal gaps above and below looks low. Its weight sits
within a few pixels of the middle instead. The badge keeps its original size
and rides on the basket's corner, so it is an accent and does not move the
balance.

## Making the PNGs

The asset catalog wants 1024 × 1024 PNGs with no alpha channel (App Store
Connect refuses an icon with transparency). On a Mac:

```bash
qlmanage -t -s 1024 -o . icon-light.svg     # writes icon-light.svg.png
mv icon-light.svg.png AppIcon-light.png
swift flatten.swift AppIcon-light.png       # redraws it without alpha
```

Repeat for `dark` and `tinted`, then copy the three PNGs into
`Pantry/Pantry/Assets.xcassets/AppIcon.appiconset/`.
