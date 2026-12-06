# #527 hairline crispness at DPR 1 and 2 (devkit #72)

glass_goals master 2c02f420 built locally (`flutter build web --release`, Flutter 3.50.2) with the devkit
submodule at f959e3b (before) and 02adc91 (after). Guest, Home tree (Xray, Parent > Child one / Child two,
Quebec), headless Chrome 1400x900 CSS px at deviceScaleFactor 1 and 2, driven by capture.sh / live.mjs / capture.json.
Child two is selected, so its two separators show the 2px active bar instead of the hairline.

Zoom crops: CSS x 200..360, y 170..230, nearest-neighbour (DPR 1 x8, DPR 2 x4).
rows.txt: every device row at CSS x=700 that differs from the page background #FEFBF1 (rows.py).

| head | DPR 1 | DPR 2 |
|---|---|---|
| f959e3b (centred, top 3.5) | two rows of #F5F1E5 (half strength) | two rows of #ECE7DA |
| 02adc91 (top 4) | one row of #ECE7DA | two rows of #ECE7DA |
