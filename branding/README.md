# RV24 logo

`rv24-icon.svg` is the app icon: hand-drawn "RV" and "24" strokes (no font needed) with a 3D
extrusion on a coral-to-violet gradient. `rv24-icon-1024.png` is its 1024 x 1024 render, and
the iOS icon sizes in `app/ios/Runner/Assets.xcassets/AppIcon.appiconset` are made from it.

To change the design, edit `make_icon.py`, then:

```sh
python3 make_icon.py rv24-icon.svg
printf '<!doctype html><body style="margin:0">%s' "$(cat rv24-icon.svg)" > /tmp/rv24.html
"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --hide-scrollbars \
  --user-data-dir=/tmp/rv24-chrome --window-size=1024,1024 --screenshot="$PWD/rv24-icon-1024.png" \
  file:///tmp/rv24.html
```

and resize `rv24-icon-1024.png` to each size listed in the icon set's `Contents.json` (for
example with `sips -z <px> <px>`).
