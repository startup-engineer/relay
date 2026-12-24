"""Extract just the desktop control styles and transport icons, never session data."""
import re
import sys
from pathlib import Path

source = Path(sys.argv[1]).read_text()
css = source.split('<style>', 1)[1].split('</style>', 1)[0]
css = re.sub(r'@(?:container|media)[^{]+\{(?:[^{}]|\{[^{}]*\})*\}', '', css)
icons = source.split('<div class="raControls">')[1].split('</div>')[0]
icons = icons.replace('data-action="play"', 'data-action="play" aria-pressed="true"')
print("""<!doctype html><meta charset=utf-8><style>
body {margin:0}
""" + css + """
#r4 .unit {border:none;border-radius:0}
#r4 .unit .row {height:78px;display:flex;align-items:center;justify-content:space-between;padding:0 17px}
#r4 .unit .row+.row {border-top:1px solid var(--line)}
#r4 .unit .row .raMeta {width:184px;padding:0;display:flex;gap:9px;background:transparent}
#r4 .row .raMix {width:134px;padding:0}
#r4 .unit .head {background:linear-gradient(#f2f0e9,#dfddd4)}
#r4 .unit .foot {background:var(--panel)}
</style><div id=r4><div class="unit hardware">
<div class="row head"><div class=raControls>""" + icons + '</div></div>')
for i, (name, peak, level, pan) in enumerate([
        ('Ting', '−17.5', -9, 0), ('All Night', '−∞', -3, -32), ('Serum Bass', '−14.0', -11, 24)]):
    bars = ''.join(f'<span><b style="transform:scaleX({x})"></b></span>'
                   for x in [(0.71, 0.65), (0, 0), (0.82, 0.77)][i])
    print(f"""<div class="row raTrack" data-chosen="{str(i==0).lower()}">
    <div class=raMeta><div class=raStripTop>
    <button class=raName><i>0{i+1}</i>{name}</button>
    <div class=raMixButtons><button aria-pressed="{str(i==1).lower()}">M</button>
    <button data-solo aria-pressed="{str(i==2).lower()}">S</button></div></div>
    <div class=raRead><div class=raPair>{bars}</div><output>{peak}</output></div></div>
    <div class=raMix><label><input type=range min=-60 max=0 value={level}><output>−{-level}.0</output></label>
    <label><input type=range data-pan min=-100 max=100 value={pan}><output>{['C','32 L','24 R'][i]}</output></label></div></div>""")
print("""<div class="row foot"><div class=raHeading>Sampler</div><div class=raModes>
<button aria-pressed=true>Full</button><button>Slice</button><button>Attack</button></div></div></div></div>""")
