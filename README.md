# OTP Box

A small Mac app that shows your login codes (OTPs) from texts and Gmail in one list. It sits in the menu bar as a key icon.

**Mac only.** Needs macOS 15 or newer. It does not work on Windows or Linux.

## Set up

1. Install Apple's free developer tools. Skip this if you already have them.

   ```bash
   xcode-select --install
   ```

2. Download and build the app.

   ```bash
   git clone https://github.com/harshith444/otp-box.git
   cd otp-box
   ./build.sh
   open "build/OTP Box.app"
   ```

A key icon shows up in the menu bar. Keep the `otp-box` folder, because the app runs from there.

## Turn on texts

1. On your iPhone, turn on **Text Message Forwarding** for your Mac (in the Messages settings).
2. On your Mac, click the key, then **Open Full Disk Access**.
3. Turn on **OTP Box**. If it isn't listed, press **+** and pick `build/OTP Box.app`.
4. Quit OTP Box and open it again.

Full Disk Access is a strong permission: it lets an app read most files on your Mac. macOS has no "Messages only" choice. OTP Box opens only the Messages file. Read the code before you allow it.

## Add Gmail

1. Turn on [2-Step Verification](https://myaccount.google.com/signinoptions/twosv) in your Google account.
2. Make an [app password](https://myaccount.google.com/apppasswords).
3. Click the key, then **Emails**. Add your address and the app password.

Do this for each Gmail. iCloud, Yahoo and other mail servers that use app passwords may work too, but sign-in has only been used with Gmail. Outlook and Hotmail don't work.

## How it keeps codes safe

- Codes stay in memory only. They go away after 10 minutes, or when you lock the Mac.
- The app connects only to the mail servers of the emails you add, always encrypted.
- It only reads. It never sends, deletes or changes a message.
- App passwords are saved in the Mac's Keychain. Email addresses are saved in the app's settings.
- A copied code is wiped from the clipboard after 1 minute.
- No tracking, no updater, no outside packages.

An app password can open your whole mailbox, so treat it like a real password. This is a personal project and has not had a professional security review.

## If something goes wrong

| Problem | Fix |
|---|---|
| No key in the menu bar | It may be hidden behind the notch. Quit another menu bar app, or run the command below |
| "Texts are off" | Turn on Full Disk Access, then quit and open the app again |
| "Sign-in failed" | Make a new app password in the right Gmail |
| Permissions are asked again | Normal after every new build |

Move the key away from the notch, then quit and open the app again:

```bash
defaults write local.otpbox "NSStatusItem Preferred Position Item-0" -float 360
```

## Remove it

Click the key, then **Emails**, and remove each email. Quit the app, delete the folder, turn off Full Disk Access, and delete the app passwords in your Google account.

## Test

```bash
./test.sh
```

This uses made-up messages only. It never opens your real texts or emails.

## Credits and license

Based on ideas from [CodeCatch](https://github.com/ugzv/CodeCatch), and some text-matching patterns are adapted from it. Licensed under [GPL-3.0](LICENSE), the same as CodeCatch.
