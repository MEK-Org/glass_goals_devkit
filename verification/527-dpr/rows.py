# Prints every device-pixel row (in a column band) whose colour differs from the page background,
# for a screenshot taken at DPR d (CSS 1400x900). usage: python3 rows.py SHOT.png DPR [x_css] [y0_css] [y1_css]
import sys, subprocess, json, numpy as np
f, d = sys.argv[1], int(sys.argv[2])
xc = int(sys.argv[3]) if len(sys.argv) > 3 else 700
y0, y1 = (int(sys.argv[4]), int(sys.argv[5])) if len(sys.argv) > 5 else (140, 380)
W, H = 1400*d, 900*d
raw = subprocess.run(['ffmpeg','-loglevel','error','-i',f,'-f','rawvideo','-pix_fmt','rgb24','-'],capture_output=True).stdout
a = np.frombuffer(raw, np.uint8).reshape(H, W, 3).astype(int)
x = xc*d
bg = a[y0*d, x]
print(f, 'DPR', d, 'x_px', x, 'bg', '#%02X%02X%02X' % tuple(bg))
for y in range(y0*d, y1*d):
    px = a[y, x]
    if np.abs(px - bg).sum() > 2:
        # horizontal extent of this colour in the row
        same = np.nonzero(np.abs(a[y] - px).sum(1) <= 2)[0]
        print(f'  row {y:5d} (css {y/d:7.2f})  #%02X%02X%02X  run x_px {same.min()}..{same.max()}' % tuple(px))
