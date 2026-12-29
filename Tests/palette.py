"""UI ink contrast. Sensor quality markers have a separate, fixed scale."""
from pathlib import Path
import re
def luma(x):
    channels = [((x >> shift) & 255) / 255 for shift in (16,8,0)]
    return sum(k*(v/12.92 if v<=.04045 else ((v+.055)/1.055)**2.4)
               for v,k in zip(channels, (.2126,.7152,.0722)))
def contrast(foreground, background):
    return (luma(foreground)+.05)/(luma(background)+.05)
source=Path("App/Interface/ScanPalette.swift").read_text()
pairs=re.findall(r"case \.(\w+):return \((0x[0-9A-F]{6}),(0x[0-9A-F]{6})\)",source)
assert len(pairs)==5 and pairs[0][1]=="0x004260"
for name,base,ink in pairs:
    fill=int(base,16)
    text=int(ink,16)
    button=contrast(0xFFFFFF,fill)
    label=contrast(text,0x2C2C2E)
    print(f"{name} white on fill {button:.2f} · label on dark {label:.2f}")
    assert min(button,label)>4.5 and contrast(text,fill)>3
