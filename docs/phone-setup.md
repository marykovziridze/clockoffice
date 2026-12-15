# ClockOffice on your phone

See which Claude Code session is waiting, and answer it from your phone, on any network. Your Mac serves the page itself, over your own private network. Nothing is hosted and nothing is public.

Setting it up takes four steps, once.

## You need

- ClockOffice on your Mac ([install](../README.md#install))
- An iPhone, or an Android phone with Chrome
- A [Tailscale](https://tailscale.com) account. Tailscale connects your own devices to each other privately, wherever they are.

## 1. Put both on Tailscale

1. Mac: install [Tailscale](https://tailscale.com/download), open it and sign in.
2. Phone: install Tailscale from the App Store or Google Play and sign in **with the same account**. It asks to add a VPN configuration (Android: a VPN connection): allow it.
3. Leave it switched on, on both.

## 2. Turn the page on

1. Right-click the ClockOffice icon in the Mac's menu bar → **Phone page** → **Turn on…**
2. Choose a passcode of 6 to 12 digits, not the one your iPhone uses.
3. A window opens with a QR code, a number for an iPhone and a fingerprint for Android. Keep it open; it closes by itself after 15 minutes. **Set up your phone…** in the same menu brings it back.

## 3. Set up the phone

Scan the QR code with the phone's camera. The page that opens shows each step.

### iPhone

1. **Get the file.** Tap Allow, then Close.
2. **Install it.** Settings → Profile Downloaded. Install it **only if the number is the one on your Mac**. "Not Signed" in red is fine: your own Mac made it.
3. **Trust it.** Settings → General → About → Certificate Trust Settings, at the very bottom. Switch on "ClockOffice on this Mac".
4. **Put it on your Home Screen.** See below.

### Android

Beta: tried on Android 15 in the emulator up to the page itself. The Home screen icon and notifications are not tried yet.

1. **Get the file.** Tap Get the file. Chrome says it can't be downloaded securely: tap Keep. It lands in Downloads.
2. **Install it.** Open Settings and search for **CA certificate**. Tap Install anyway and pick `ClockOffice.crt`. Not found? Security & privacy → More security settings → Encryption & credentials → Install a certificate → CA certificate. The names differ a little between makes.
3. **Check it.** Search Settings for **Trusted credentials**, open it, tap User, then ClockOffice on this Mac. Its SHA-256 fingerprint must start with the one on your Mac (for example `B2:70:00:CE`). If not, tap Uninstall.
4. **Put it on your Home screen.** See below.

The file is a certificate: it is how your phone knows it is talking to your Mac. It works for that one address only.

### Put it on your Home Screen

It then opens like an app, full screen, and only from there can it send you notifications. On the setup page, tap **Open ClockOffice** first.

**iPhone (Safari)**
1. Tap Safari's menu, next to the address, then **Share**.
2. Tap **Add to Home Screen**. Not there? Tap **View More** first.
3. Tap **Add**, top right. The ClockOffice clock is on your Home Screen.

**Android (Chrome)**
1. Tap Chrome's menu ⋮, top right.
2. Tap **Add to Home screen**, then **Install**.
3. The icon lands among your apps. Hold it and drag it onto a Home screen page if it isn't there already.

Open ClockOffice from that icon from now on, not from the browser.

## 4. Choose what the phone may do

- **Answer:** on the Mac, Phone page → **Answer from the phone**. Until then the phone can only look. Whoever has your unlocked phone and the passcode can then have Claude change files on your Mac.
- **Type messages:** for sessions in VS Code or an editor built on it, right-click the icon → **Set up replying in …**. Questions, plans and permissions can be answered without it.
- **Notifications:** open ClockOffice from its Home Screen icon and tap **Turn on** at the foot of the list.

## Every day

Open the icon and enter your passcode. It stays unlocked for five minutes.

The Mac has to be awake, with ClockOffice and Tailscale running. On the charger ClockOffice keeps it awake; on battery or with the lid closed it sleeps as usual.

## When something doesn't work

| You see | Do this |
|---|---|
| "Can't reach your Mac" | Wake the Mac. Check that ClockOffice is running and Tailscale is on, on both. |
| "Tailscale did not answer" on the Mac | Open the Tailscale app, then Phone page → Try again. If it stays stuck, restart the Mac. |
| "This Mac has no name in your Tailscale network" | Switch on MagicDNS on the DNS page of Tailscale's admin console (on by default for accounts made since October 2022). |
| No "Profile Downloaded" in Settings (iPhone) | Look in General → VPN & Device Management. |
| Android: no icon after Install | Check that the phone is signed in to Google Play: Chrome installs the icon through it. |
| Android: Chrome says the connection is not private | Do "Install it" in step 3 again: it has to be a CA certificate, not a VPN & app user certificate. |
| Safari says the connection is not private | Do "Trust it" in step 3 again. |
| The phone stays locked after five wrong passcodes | On the Mac: Phone page → 5 wrong passcodes: let the phone try again. |
| No "Turn on" for notifications | Open the page from the Home Screen icon, not in Safari. |
| "Make a new certificate" | Choose it in the Phone page menu, then do step 3 again. A certificate lasts 820 days. |
| The page looks old after an update | Swipe the app away and open it again. |

## Take it away

1. Mac: Phone page → **Turn off**.
2. iPhone: delete the icon, then Settings → General → VPN & Device Management → ClockOffice → Remove Profile.
3. Android: delete the icon, then Settings → Encryption & credentials → Trusted credentials → User → ClockOffice on this Mac → Remove.

What it can do: [mac/README.md](../mac/README.md#phone-page-off-by-default). What leaves your Mac: [PRIVACY.md](../PRIVACY.md#the-phone-page).
