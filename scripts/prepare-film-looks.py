"""Convert CC BY-SA Hald sources to small sRGB cubes; run with Pillow + numpy.
Sources stay in /tmp; only derived profile data and its credits are shipped.
"""
from pathlib import Path
from urllib.request import urlopen
from urllib.parse import quote
import numpy as np
from PIL import Image

root = Path(__file__).resolve().parents[1] / 'Wooper/Film/Looks'
root.mkdir(parents=True, exist_ok=True)
base = 'https://raw.githubusercontent.com/cedeber/hald-clut/3b3180f82d4dcea1e6e8c5648473539a910d7f49/'
profiles = {
    'everyday': 'Color/Fuji/Fuji Astia 100F.png',
    'nature': 'Color/Fuji/Fuji Velvia 50.png',
    'night': 'Color/Fuji/Fuji Superia 800 2.png',
}
for name, filename in profiles.items():
    source = Path('/tmp/wooper-film-sources') / (name + '.png')
    source.parent.mkdir(exist_ok=True)
    source.write_bytes(urlopen(base + quote('HaldCLUT/Film Simulation/' + filename)).read())
    im = Image.open(source).convert('RGB')
    pixels = np.asarray(im, dtype=np.float32).reshape(-1, 3) / 255
    dim = round(pixels.shape[0] ** (1/3))
    assert dim ** 3 == pixels.shape[0]
    values = np.linspace(0, dim - 1, 33)
    lo = np.floor(values).astype(int)
    hi = np.minimum(lo + 1, dim - 1)
    f = values - lo
    cube = np.zeros((33, 33, 33, 4), dtype='<f4')
    cube[:, :, :, 3] = 1
    for bz in range(2):
        for gy in range(2):
            for rx in range(2):
                bi, gi, ri = [hi if flag else lo for flag in (bz, gy, rx)]
                bw, gw, rw = [f if flag else 1-f for flag in (bz, gy, rx)]
                idx = bi[:, None, None] * dim * dim + gi[None, :, None] * dim + ri[None, None, :]
                cube[:, :, :, :3] += pixels[idx] * (bw[:, None, None] * gw[None, :, None] * rw[None, None, :])[:, :, :, None]
    (root / (name + '.film-lut')).write_bytes(cube.tobytes())
    print(name, cube.nbytes)
(root / 'Film-Looks-Credits.txt').write_bytes(urlopen(base + 'HaldCLUT/Film%20Simulation/README.txt').read())
(root / 'Papery-Film-Credits.txt').write_text('''Papery film color profiles

Based on the RawTherapee Film Simulation Collection (2015-09-20), by Pat David,
Pavlov Dmitry and Michael Ezra. Licensed under CC BY-SA 4.0:
https://creativecommons.org/licenses/by-sa/4.0/

Source revision: 3b3180f82d4dcea1e6e8c5648473539a910d7f49
Source: https://github.com/cedeber/hald-clut/tree/master/HaldCLUT/Film%20Simulation
Guide: https://rawpedia.pixls.us/film_simulation/

Modifications: Hald PNGs resampled using trilinear interpolation into 33x33x33
RGBA little-endian Float32 sRGB color cubes. These adapted profile data files
remain available under CC BY-SA 4.0. Regenerate with scripts/prepare-film-looks.py.

everyday: Fuji Astia 100F.png
nature: Fuji Velvia 50.png
night: Fuji Superia 800 2.png

Film names identify the emulations only. Papery is not affiliated with the
film manufacturers or Chromagraph, and does not use Chromagraph's color science.
Grain, glow, exposure and warmth are separate Papery effects.
''')
