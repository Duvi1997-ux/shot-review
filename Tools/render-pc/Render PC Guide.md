# Render PC guide: send Blender renders to render-pc

Nov 25, 2026 · Duvan

Set up once, then send any Blender render to Duvan's render PC (NVIDIA RTX 3090) from anywhere with one click: Submit to Flamenco.

## Before you start

Duvan gives you access first; you can't connect until he does.

**Duvan does (once):**

- [ ] Shares the machine `render-pc` with your Tailscale account and limits it to Flamenco (port 8080).
- [ ] Sends you the share link.

**You need:**

- A computer with internet (Windows or Mac).
- A free Tailscale account.
- Blender **5.3.0**, exactly the same version as the render PC.
- Your project saved as a `.blend` file.

## One-time setup

Do these steps once; it takes about 15 minutes.

1. **Install Tailscale** from [tailscale.com/download](https://tailscale.com/download) and sign in with your own account (Google, Microsoft or email).
2. **[Open Duvan's invite link](https://login.tailscale.com/admin/invite/aajFJLapsMeSfuenNUuH11)** and accept it. `render-pc` now shows in your Tailscale machine list.
3. **Check you can reach it:** open <http://render-pc:8080> in your browser. You should see the Flamenco page.
   - If it doesn't load, use the address `http://100.100.80.59:8080` instead, and use that address everywhere below.
4. **Install Blender 5.3.0** from [blender.org/download](https://www.blender.org/download/). Another version can render differently or fail.
5. **Download the Flamenco add-on:** on the Flamenco page, click the link to get the Blender add-on. It downloads a `.zip`; don't unzip it.
6. **Install the add-on in Blender:** Edit → Preferences → Add-ons → the ⌄ menu (top right) → Install from Disk… → pick the `.zip` → make sure it's ticked.
7. **Connect the add-on:** in the same add-on's settings, set **Manager URL** to `http://render-pc:8080` (or the 100.100.80.59 address) and click the button to check the connection. It should say it's connected to Flamenco 3.9.3.

## Prepare your scene

Check these before every render; most failed renders come from one of them.

- [ ] **Graphics card on (Cycles only):** Render Properties → Device = **GPU Compute**. On CPU it renders about 10× slower.
- [ ] **Output is images, not video:** Output Properties → File Format = **PNG** (or OpenEXR). Flamenco makes the preview video itself.
- [ ] **Frame range** is what you want (Start / End).
- [ ] **Textures travel with the file:** File → External Data → **Make Paths Relative**, and keep textures inside your project folder. Or use File → External Data → Pack Resources.
- [ ] **Fonts packed:** if you use text objects with your own fonts, pack them (File → External Data → Pack Resources).
- [ ] **Saved:** Flamenco sends the file as saved on disk, not what's open on screen.

## Send a render

Every render after setup is the same few clicks. Tailscale must be running.

1. Open your saved `.blend` in Blender 5.3.0.
2. Go to **Output Properties** (the printer icon) and open the **Flamenco** panel.
3. Click the refresh button next to the job type to fetch the job types, then choose **Simple Blender Render**.
4. Fill in the settings:
   - **Frames:** the range to render, e.g. `1-250` (the scene range is filled in for you).
   - **Chunk Size:** frames per piece of work. `10` is a good start; use `50` or more for very fast renders.
   - **Render Output Root:** `D:/Flamenco/renders/<your-name>`, for example `D:/Flamenco/renders/carlos`. This is a folder on the render PC; keep the `D:/` and the forward slashes.
   - **Add Path Components:** `0`.
5. Click **Submit to Flamenco**.
6. Blender shows the upload. The first time, it sends your file and every texture, which can take a while on a slow connection. Next times it only sends files that changed.

## Watch it and get your files

Follow your job live on the Flamenco page; the finished files stay on the render PC until Duvan sends them.

- **Progress:** open <http://render-pc:8080> → **Jobs**. Click your job to see each piece of work, its log, and the last rendered frame.
- **Where the files go:** `D:\Flamenco\renders\<your-name>\<job name>\<date and time>\` on the render PC: one PNG per frame plus a preview `.mp4` made at the end.
- **Getting them:** for now, ask Duvan. He can send you the preview video, or give you read access to the renders folder so you can copy what you need.
- **Speed guide:** a 1080p Cycles frame at 1,024 samples took about 36 seconds on the RTX 3090. A light EEVEE frame at 720p takes under half a second.

## House rules

The render PC has one graphics card shared by everyone, so jobs wait in line.

- **One job at a time per person.** Big final renders: tell Duvan before you send them.
- **Only touch your own jobs.** Anyone on the Flamenco page can pause, cancel or delete any job, so be careful what you click.
- **No scripts or add-ons in your file** that you don't need for the render. Scripts in a `.blend` run on the render PC.
- **Test small first:** render a few frames (e.g. `1-10`) before sending the whole range.
- **Don't share your access** or the share link with anyone else.

## If something goes wrong

Most problems are one of these; if yours isn't, send Duvan a screenshot of the error.

| Problem | Fix |
| --- | --- |
| Flamenco page won't open | Make sure Tailscale is on and connected. Try `http://100.100.80.59:8080`. If `render-pc` is missing from Tailscale, ask Duvan to re-share it. |
| Add-on says it can't connect | Check the Manager URL has `http://` and `:8080`. Same fixes as above. |
| Job fails right away | Open the job, click the failed task, read the log. Usually a missing texture or the wrong Blender version. |
| Pink or missing textures in the render | Textures weren't sent: Make Paths Relative or Pack Resources, save, submit again. |
| Very slow render | Device is set to CPU. Set Render Properties → Device to GPU Compute. |
| Job sits on "queued" | Someone else's job is rendering, or the render PC is off. Check the Workers page: render-pc should be awake. |
| Upload is very slow | Normal the first time on a slow connection. Later uploads only send changed files. |

## En español

Configura todo una vez y después envía cualquier render de Blender a la PC de render de Duvan (RTX 3090) con un clic.

**Configuración (una sola vez):**

1. Instala **Tailscale** ([tailscale.com/download](https://tailscale.com/download)) e inicia sesión con tu propia cuenta.
2. Abre [el enlace de invitación de Duvan](https://login.tailscale.com/admin/invite/aajFJLapsMeSfuenNUuH11) y acéptalo. `render-pc` aparecerá en tu lista de Tailscale.
3. Abre <http://render-pc:8080> en el navegador. Si no carga, usa `http://100.100.80.59:8080`.
4. Instala **Blender 5.3.0** (la misma versión exacta).
5. En la página de Flamenco, descarga el add-on de Blender (un `.zip`, no lo descomprimas).
6. En Blender: Edit → Preferences → Add-ons → menú ⌄ → Install from Disk… → elige el `.zip` y actívalo.
7. En la configuración del add-on, pon **Manager URL** = `http://render-pc:8080` y verifica la conexión.

**Antes de cada render:**

- [ ] Render Properties → Device = **GPU Compute** (con Cycles).
- [ ] Output Properties → File Format = **PNG** (no video).
- [ ] File → External Data → **Make Paths Relative** (o Pack Resources), y guarda el archivo.

**Enviar un render:**

1. Output Properties → panel **Flamenco** → actualiza los tipos de trabajo y elige **Simple Blender Render**.
2. **Render Output Root:** `D:/Flamenco/renders/<tu-nombre>`; **Add Path Components:** `0`; **Chunk Size:** `10`.
3. Clic en **Submit to Flamenco**. La primera subida tarda más; las siguientes solo envían lo que cambió.
4. Sigue el progreso en <http://render-pc:8080> → Jobs. Los archivos quedan en la PC de render; pídeselos a Duvan.

**Reglas:** un trabajo a la vez, toca solo tus propios trabajos, prueba primero con pocos cuadros (`1-10`), y no compartas tu acceso.
