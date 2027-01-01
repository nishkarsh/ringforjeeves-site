# Installing Jeeves in your own Google Cloud

The page at <https://ringforjeeves.com/install/> carries an **Open in Cloud
Shell** button. It clones this repository into Google Cloud Shell, opens the
terminal in this folder, and shows `tutorial.md` as a guide beside it. The
guide walks the owner through choosing a project, Tailscale, and running:

```sh
JEEVES_GCP_PROJECT=<the project picked in the guide> bash install.sh gcp
```

| File | What it is |
|---|---|
| `index.html` | The page with the button |
| `tutorial.md` | The Cloud Shell guide |
| `install.sh`, `cloud/jeeves-boot.sh`, `qr.py` | The installer, copied unchanged from Jeeves's `deploy/public` folder |

The installer files are copies. Change them in Jeeves's `deploy/public`, where
they are tested, then copy them here again; never edit them in this folder.
They hold no secrets, and none of the code of Jeeves himself beyond the
machine's own updater, which the boot script lays down.

Since GitHub Pages serves this folder, the installer also runs straight from
the site, with no button:

```sh
curl -fsSL https://ringforjeeves.com/install/install.sh | JEEVES_DEPLOY_BASE=https://ringforjeeves.com/install bash -s -- gcp
```
