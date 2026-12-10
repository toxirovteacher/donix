# Photo tools

How the dish photos in `img/m/` were made, so new photos (for example the owner's own) get the same look.

1. `upscale.py in out`: enlarges every `.png` in `in/` 4x with Real-ESRGAN x4plus (plain PyTorch; download
   `RealESRGAN_x4plus.pth` from the Real-ESRGAN GitHub releases next to the script first).
2. `stage.py out staged`: cuts each dish out of its white or orange menu background and sets it on the dark
   "grill" stage (960×720, the card colour #161311 with an orange glow), saved as WebP.

The originals were cut from Donix's Instagram menu posts (pizza menu of 20 Sep, main menu of 21 Oct).
