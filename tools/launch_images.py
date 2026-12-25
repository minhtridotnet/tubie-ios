"""Classic launch artwork and the corresponding iOS 7+ bundle entries."""
LAUNCH = {
    "Default.png": (320, 480),
    "Default@2x.png": (640, 960),
    "Default-568h@2x.png": (640, 1136),
    # The Plus launch screen renders at 1242x2208 before downsampling to the physical panel.
    "Default-1080p.png": (1080, 1920),
    "Default-1080p-Landscape.png": (1920, 1080),
    "Default-Portrait~ipad.png": (768, 1004),
    "Default-Portrait@2x~ipad.png": (1536, 2008),
    "Default-Landscape~ipad.png": (1024, 748),
    "Default-Landscape@2x~ipad.png": (2048, 1496),
}

# Name, minimum OS, scale and portrait point dimensions.
SCREENS = (
    ("Default-667h", "8.0", 2, 375, 667),
    ("Default-736h", "8.0", 3, 414, 736),
    ("Default-812h", "11.0", 3, 375, 812),
    ("Default-844h", "14.0", 3, 390, 844),
    ("Default-896h", "12.0", 2, 414, 896),
    ("Default-896h", "12.0", 3, 414, 896),
    ("Default-926h", "14.0", 3, 428, 926),
    ("Default-1024h", "7.0", 2, 768, 1024),
    ("Default-1080h", "13.0", 2, 810, 1080),
    ("Default-1112h", "10.3", 2, 834, 1112),
    ("Default-1194h", "12.1", 2, 834, 1194),
    ("Default-1366h", "9.0", 2, 1024, 1366),
)

def entries(ipad):
    result = []
    for name, minimum, scale, width, height in SCREENS:
        if (width >= 768) != ipad:
            continue
        for orientation in ("Portrait", "Landscape"):
            if orientation == "Landscape" and not ipad and width < 414:
                continue
            base = name + ("-Landscape" if orientation == "Landscape" else "")
            pixels = (width * scale, height * scale)
            if orientation == "Landscape":
                pixels = pixels[::-1]
            LAUNCH["%s@%dx.png" % (base, scale)] = pixels
            entry = dict(UILaunchImageName=base, UILaunchImageMinimumOSVersion=minimum,
                         UILaunchImageOrientation=orientation, UILaunchImageSize="{%d, %d}" % (width, height))
            if entry not in result:
                result.append(entry)
    return result

PHONE = entries(False)
PAD = entries(True)
for height, name in ((480, "Default"), (568, "Default-568h")):
    PHONE.insert(0, dict(UILaunchImageName=name, UILaunchImageMinimumOSVersion="7.0",
                         UILaunchImageOrientation="Portrait", UILaunchImageSize="{320, %d}" % height))
for orientation in ("Portrait", "Landscape"):
    name = "Default-1024h" + ("-Landscape" if orientation == "Landscape" else "")
    LAUNCH[name + ".png"] = (768, 1024) if orientation == "Portrait" else (1024, 768)
