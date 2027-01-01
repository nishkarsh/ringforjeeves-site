# Install Jeeves in your Google Cloud

<walkthrough-tutorial-duration duration="30"></walkthrough-tutorial-duration>

## Welcome

This guide puts Jeeves on one small machine in **your own** Google Cloud
project: always on, with no door open to the internet. Your phone reaches him
through a private Tailscale network of your own. Nothing of your affairs
passes through us: our services see only your licence's number, when he
fetches Jeeves and checks for updates, and when he rings your phone
(ringforjeeves.com/privacy says exactly what).

Have these to hand before you start:

* **Your licence.** Open the `.jeeveslicence` file in any text editor, or the
  mail it came in, so you can copy all of it.
* **Your phone**, with Jeeves for iPhone or Jeeves for Android installed.
* **A Claude subscription** in your name. Jeeves thinks with it.

It takes about half an hour, most of it waiting. Google charges your project
for what he uses: his machine is Google's smallest, which its free tier may
cover, but his way out to the internet, snapshots, bucket and keys' store are
charged at Google's prices.

Click **Start**.

## Pick your project

Choose the project Jeeves will live in, or make a new one. It needs billing
(or Google's Free Trial) turned on.

<walkthrough-project-setup billing="true"></walkthrough-project-setup>

On a Free Trial, upgrade to a paid account before the trial ends. If you
don't, Google stops Jeeves and deletes him a month later.

Click **Next**.

## Your private network: Tailscale

Jeeves opens no port to the internet, so your phone reaches him through a
*tailnet*, a private network of your own. Make it **in your own name**, not
in the name of whoever is helping you: the admin of a tailnet can reach every
machine on it.

1. Go to [tailscale.com](https://tailscale.com) and sign in with your own
   Google, Apple or Microsoft account. The free plan is enough.
2. Install **Tailscale** on your phone and sign in with the same account.
3. In the [admin console's DNS page](https://login.tailscale.com/admin/dns),
   check that MagicDNS is on, and under **HTTPS Certificates** press
   **Enable HTTPS**. Without it he can't offer you an invitation.

Click **Next**.

## Let him be tagged, and make his key

1. Open the [access controls](https://login.tailscale.com/admin/acls/file).
   If no line begins `"tagOwners"`, paste this just after the very first `{`:

   ```json
   "tagOwners": { "tag:jeeves": ["autogroup:admin"] },
   ```

   If a `"tagOwners"` line is already there, add only
   `"tag:jeeves": ["autogroup:admin"],` inside its braces. Then **Save**.
2. Open [Keys](https://login.tailscale.com/admin/settings/keys) and press
   **Generate auth key**. Choose:
   * Reusable **off**, Ephemeral **off**
   * Expiration **7 days**
   * Tags **on**, `tag:jeeves`
   * Pre-approved **on**, if it is shown
3. Copy the `tskey-auth-…` key. It is shown only once. Keep it private until
   the installer asks for it, and don't send it in a chat.

Click **Next**.

## Run the installer

The installer runs in the **terminal at the bottom of the screen**.

Next to the grey box below are two small icons. Click the one that **looks
like a terminal** (not the copy icon), and the command is typed into the
terminal for you. If it doesn't start by itself, click in the terminal and
press **Enter**.

```sh
JEEVES_GCP_PROJECT=<walkthrough-project-id/> bash install.sh gcp
```

If Google asks you to **Authorize** Cloud Shell, agree: the installer makes
Jeeves's machine in your project with your own sign-in.

It asks you three things. Your answers to the first two are hidden as you
paste:

1. **Your Tailscale key**: paste the `tskey-auth-…` key, then press Enter.
2. **Your licence**: paste the **whole** licence file, exactly as you copied
   it. Don't type anything else.
3. **Your timezone**: press Enter to accept the suggestion, or type yours,
   such as `Europe/London`.

Click **Next** while it works.

## While he takes up his post

The installer names anyone else who has access to your project. Then it
makes his machine, his private network, his backup bucket and the store
for his keys. Then it waits for him to fetch Jeeves with your licence and
join your tailnet. This takes **10 to 15 minutes**.

* Keep this tab open. Cloud Shell closes after 40 minutes with nothing
  typed.
* **If it stops**, it says why, and shows a line to run again. Fix what it
  names, then run that line exactly as shown. The installer looks first and
  makes only what is missing, so running it again is always safe. If you
  are asked again for a key, Enter keeps the one you already gave.
* **If Cloud Shell closed** before he was ready, click the button on
  ringforjeeves.com again and run the same command. It continues from where
  it stopped.

Click **Next**.

## Scan your invitation

When he is ready, the installer shows **his invitation as a code**. If it
asks you to widen the window, drag the terminal's top edge up, or use the
terminal's maximise button, until the code fits.

On your phone, with Tailscale on:

1. Open Jeeves and **scan the code**. Your phone becomes his owner.
2. If Jeeves asks for your licence, present it. (The installer normally
   hands it to him already.)
3. Sign him in with **your Claude subscription**.

Then arm his backups from Jeeves on your phone, iPhone or Android:
**Orders › Safekeeping › Arm backups…** He shows you twelve words once; write
them down. Away from his machine, nobody can open his backups without them,
us included.

To pair another phone of yours later, ask from the phone that is already
his: on the iPhone, **Orders › Phones and devices › Another phone**; on
Android, **Orders › The connection › Invite another phone of mine**.

## Done

<walkthrough-conclusion-trophy></walkthrough-conclusion-trophy>

Jeeves is now in service from your own Google Cloud.

**Another household** in the same project gets its own machine, disk, keys
and backup bucket, though anyone with access to the project can reach both;
give it a name of its own:

```sh
JEEVES_NAME=jeeves-priya JEEVES_GCP_PROJECT=<walkthrough-project-id/> bash install.sh gcp
```

**To take him down**, run the same command with `leave` at the end. It
keeps his backups and a last snapshot of his disk, and asks you to type his
name before it removes anything:

```sh
JEEVES_GCP_PROJECT=<walkthrough-project-id/> bash install.sh gcp leave
```

Questions are welcome at support@ringforjeeves.com.
