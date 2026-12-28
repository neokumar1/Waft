# Installing Waft

The [README](../README.md#install) has the short version. This page is for when you want to know more, or when something doesn't go as described.

You need a Mac with Apple silicon and macOS 26 or later. **Apple menu > About This Mac** shows both: the chip's name starts with "Apple", followed by M1 or a higher number.

## When macOS stops you

Waft has no paid Apple signature, so macOS asks you to decide. **Done** closes the message and leaves Waft where it is. **Move to Trash** deletes it.

| What you see | What to do |
|---|---|
| No **Open Anyway** button | Open Waft again, click **Done**, and go back to System Settings. The button stays for about an hour. |
| Still no button | On a Mac from work or school, an administrator may have turned this off. |
| "Waft is damaged" | The download isn't complete. Delete it and download it again. |
| "First, drag Waft to Applications" | You opened Waft inside the installer. Quit it, drag it over, and open the one in Applications. |

## When no window opens

After the first time, Waft opens in the menu bar only. Click the temperature there and choose **Open Waft**, or open Waft a second time.

If you can't see the temperature, the menu bar may be full, and macOS hides what doesn't fit. Opening Waft a second time works then too. To get the window every time, turn off **Keep Waft in the menu bar** in Waft's settings.

## Fan control

Setting it up is optional. Waft shows temperatures without it.

macOS lets only an administrator change fan speeds, so Waft installs a small helper and macOS asks for an administrator's name and password. The password goes to macOS, never to Waft. This happens once on each Mac. macOS offers Touch ID here only to apps with a paid Apple signature, so it has to be the password. [What the helper may do](../README.md#is-it-safe-to-control-the-fans).

If you chose **Later**, pick Smart, Manual or Max whenever you like and Waft asks again. Macs without fans, such as the MacBook Air, skip this step.

## Opening Waft at login

Turn it on in the last step, or in Waft's settings. If macOS wants your permission first, Waft shows a button that opens the right page of System Settings.

## The installer

After the first steps, Waft offers to move the installer to the Trash. macOS may ask whether Waft can use your Downloads folder, because that's where the file is. If you say no, Waft shows you the file in Finder and you can delete it yourself.

## Updating

1. Quit Waft with the power button in its menu.
2. Download the new version, open it, and drag Waft onto the Applications folder. Choose **Replace**.
3. Open Waft, and allow it in System Settings as you did the first time.

Your settings stay, and so does the fan helper: it recognises the new version by its certificate and updates itself. If you build Waft yourself, there's no certificate, and the helper needs your password again after every change.

## Seeing the first steps again

Choose **Help > Welcome to Waft**.

## Removing Waft

Click **Remove…** next to the fan helper in Waft's settings, then drag Waft to the Trash.

## Still stuck?

Choose **Help > Report a Problem** in Waft, or [open a report here](https://github.com/neokumar1/Waft/issues/new/choose) if Waft doesn't open.
