"""src/app.html + vendor/ -> index.html (tek dosya, GitHub Pages bunu sunar)."""
from pathlib import Path
r = Path(__file__).parent
s = (r / 'src/app.html').read_text(encoding='utf-8')
s = s.replace('/*@LENISCSS@*/', (r / 'vendor/lenis.css').read_text(encoding='utf-8'))
s = s.replace('/*@LENIS@*/', (r / 'vendor/lenis.min.js').read_text(encoding='utf-8').replace('//# sourceMappingURL=lenis.min.js.map', ''))
s = s.replace('/*@QR@*/', (r / 'vendor/qrcode.min.js').read_text(encoding='utf-8'))
s = s.replace('/*@FONTS@*/', (r / 'src/fonts.css').read_text(encoding='utf-8') + (r / 'src/fonts-ar.css').read_text(encoding='utf-8'))
s = s.replace('/*@LANG@*/', (r / 'src/lang.js').read_text(encoding='utf-8'))
(r / 'index.html').write_text(s, encoding='utf-8')
print('index.html yazıldı')
