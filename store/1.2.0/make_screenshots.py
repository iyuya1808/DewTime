"""ストア画像（1320x2868）を作る。使い方: python3 make_screenshots.py <撮影した画面のフォルダ>

背景の水位が1枚目から5枚目へ減っていき、6枚目で水槽になる。
"""
import pathlib, subprocess, sys, tempfile

CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
SHOTS = pathlib.Path(sys.argv[1]).resolve()
OUT = pathlib.Path(__file__).parent / "screenshots"
W, H = 1320, 2868

# 画面, 見出し, 添え書き, 背景の水面の高さ（上からの割合）
PAGES = [
    ("running", "あと何分か、<br>ひと目でわかる", "", 0.30),
    ("lock", "残り5分を、<br>ちゃんと知らせる", "10・5・3・1分前に通知（分数は選べます）", 0.44),
    ("alarm", "出る時刻は、<br>マナーモードでも鳴る", "アラームは iOS 26 以降", 0.58),
    ("idle", "朝はスタートを<br>押すだけ", "いつも家を出る時刻を覚えます", 0.70),
    ("extended", "間に合わない日は<br>＋5分", "通知もアラームも、新しい時刻に合わせます", 0.84),
    ("aquarium", "時間どおりに出ると、<br>水槽がにぎやかに", "", 0.0),
]

HTML = """<!doctype html><meta charset="utf-8"><style>
*{{margin:0;box-sizing:border-box}}
body{{width:{W}px;height:{H}px;overflow:hidden;position:relative;background:#eaf7fb;
font-family:"Hiragino Sans","Hiragino Kaku Gothic ProN",sans-serif;color:{ink}}}
svg{{position:absolute;inset:0}}
header{{position:absolute;top:110px;height:606px;left:0;right:0;text-align:center;display:flex;flex-direction:column;justify-content:center}}
h1{{font-size:{size}px;font-weight:800;line-height:1.28;letter-spacing:-.02em;font-feature-settings:"palt"}}
p:empty{{display:none}}
p{{margin-top:34px;font-size:54px;font-weight:600;font-feature-settings:"palt"}}
.phone{{position:absolute;left:50%;top:716px;width:980px;transform:translateX(-50%);
padding:22px;border-radius:150px;background:#0b1220;box-shadow:0 0 0 4px #33415c inset,0 40px 90px rgba(4,26,52,.35)}}
.phone img{{display:block;width:100%;border-radius:128px}}
</style><body>{water}<header><h1>{title}</h1><p>{sub}</p></header>
<div class="phone"><img src="{img}"></div></body>"""


def water(level):
    if level == 0:
        return f'<svg viewBox="0 0 {W} {H}"><defs><linearGradient id="g" x2="0" y2="1"><stop stop-color="#0d6fb8"/><stop offset="1" stop-color="#06274a"/></linearGradient></defs><rect width="{W}" height="{H}" fill="url(#g)"/></svg>'
    y = H * level
    return (f'<svg viewBox="0 0 {W} {H}"><defs><linearGradient id="g" x2="0" y2="1"><stop stop-color="#4fd3f2"/>'
            f'<stop offset="1" stop-color="#1d8fe0"/></linearGradient></defs>'
            f'<path fill="url(#g)" d="M0 {y} C 330 {y-60}, 560 {y+70}, 860 {y+10} S 1200 {y-40}, {W} {y} V{H} H0Z"/></svg>')


OUT.mkdir(exist_ok=True)
for i, (shot, title, sub, level) in enumerate(PAGES, 1):
    img = SHOTS / f"{shot}.png"
    if not img.exists():
        print("画面がありません:", img.name)
        continue
    html = HTML.format(W=W, H=H, title=title, sub=sub, img=img.as_uri(), water=water(level),
                       ink="#ffffff" if level == 0 else "#06203f", size=122)
    with tempfile.TemporaryDirectory() as d:
        page = pathlib.Path(d) / "p.html"
        page.write_text(html, encoding="utf-8")
        subprocess.run([CHROME, "--headless=new", f"--user-data-dir={d}/c", "--hide-scrollbars", "--force-device-scale-factor=1",
                        "--allow-file-access-from-files", f"--window-size={W},{H}", f"--screenshot={OUT / f'{i}-{shot}.png'}",
                        page.as_uri()], check=True, capture_output=True, timeout=60)
    print(i, shot)
