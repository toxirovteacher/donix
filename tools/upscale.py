"""Real-ESRGAN x4plus (RRDBNet) in plain PyTorch, so no basicsr/torchvision is needed."""
import sys, glob, os, time
import numpy as np, torch, torch.nn as nn, torch.nn.functional as F
from PIL import Image
torch.set_num_threads(2)

class RDB5(nn.Module):
    def __init__(s, nf=64, gc=32):
        super().__init__()
        s.conv1 = nn.Conv2d(nf, gc, 3, 1, 1); s.conv2 = nn.Conv2d(nf + gc, gc, 3, 1, 1); s.conv3 = nn.Conv2d(nf + 2 * gc, gc, 3, 1, 1)
        s.conv4 = nn.Conv2d(nf + 3 * gc, gc, 3, 1, 1); s.conv5 = nn.Conv2d(nf + 4 * gc, nf, 3, 1, 1); s.lrelu = nn.LeakyReLU(0.2, True)
    def forward(s, x):
        x1 = s.lrelu(s.conv1(x)); x2 = s.lrelu(s.conv2(torch.cat((x, x1), 1))); x3 = s.lrelu(s.conv3(torch.cat((x, x1, x2), 1)))
        x4 = s.lrelu(s.conv4(torch.cat((x, x1, x2, x3), 1))); x5 = s.conv5(torch.cat((x, x1, x2, x3, x4), 1))
        return x5 * 0.2 + x

class RRDB(nn.Module):
    def __init__(s, nf=64, gc=32):
        super().__init__(); s.rdb1 = RDB5(nf, gc); s.rdb2 = RDB5(nf, gc); s.rdb3 = RDB5(nf, gc)
    def forward(s, x): return s.rdb3(s.rdb2(s.rdb1(x))) * 0.2 + x

class RRDBNet(nn.Module):
    def __init__(s, nb=23, nf=64, gc=32):
        super().__init__()
        s.conv_first = nn.Conv2d(3, nf, 3, 1, 1); s.body = nn.Sequential(*[RRDB(nf, gc) for _ in range(nb)])
        s.conv_body = nn.Conv2d(nf, nf, 3, 1, 1); s.conv_up1 = nn.Conv2d(nf, nf, 3, 1, 1); s.conv_up2 = nn.Conv2d(nf, nf, 3, 1, 1)
        s.conv_hr = nn.Conv2d(nf, nf, 3, 1, 1); s.conv_last = nn.Conv2d(nf, 3, 3, 1, 1); s.lrelu = nn.LeakyReLU(0.2, True)
    def forward(s, x):
        f = s.conv_first(x); f = f + s.conv_body(s.body(f))
        f = s.lrelu(s.conv_up1(F.interpolate(f, scale_factor=2, mode='nearest')))
        f = s.lrelu(s.conv_up2(F.interpolate(f, scale_factor=2, mode='nearest')))
        return s.conv_last(s.lrelu(s.conv_hr(f)))

net = RRDBNet()
sd = torch.load('RealESRGAN_x4plus.pth', map_location='cpu')
sd = sd.get('params_ema', sd.get('params', sd))
net.load_state_dict(sd, strict=True); net.eval()
src_dir, out_dir = sys.argv[1], sys.argv[2]
os.makedirs(out_dir, exist_ok=True)
for fp in sorted(glob.glob(os.path.join(src_dir, '*.png'))):
    t = time.time()
    im = np.asarray(Image.open(fp).convert('RGB')).astype(np.float32) / 255.0
    x = torch.from_numpy(im.transpose(2, 0, 1))[None]
    pad = 10   # reflect-pad so the edges upscale cleanly, then crop the padding back off
    x = F.pad(x, (pad, pad, pad, pad), mode='reflect')
    with torch.no_grad():
        y = net(x).clamp(0, 1)[0, :, pad * 4:-pad * 4, pad * 4:-pad * 4]
    Image.fromarray((y.numpy().transpose(1, 2, 0) * 255.0).round().astype(np.uint8)).save(os.path.join(out_dir, os.path.basename(fp)))
    print(os.path.basename(fp), im.shape[1], 'x', im.shape[0], '->', y.shape[2], 'x', y.shape[1], f'{time.time() - t:.1f}s', flush=True)
print('done')
