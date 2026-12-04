# Photos Backup

Photos Backup exports original photos and videos from Apple Photos to a folder you choose. It requires macOS 26 or later. The repository includes Swift source and a Bash launcher for Automator. The app uses macOS permissions for the Photos library and the destination folder. The launcher opens the app, where you can see progress and results.

## First backup (about 2 minutes to set up)

1. [Build the app](#build-from-source), then open `Photos Backup.app` in the repository folder. Connect your backup drive if you use one.
2. Click **Choose Backup Folder…** and select where to save your backup.
3. Click **Preview**, immediately to the left of **Back Up Now**. Grant Photos access when macOS asks. A successful preview shows **Confirmed backups** and **Originals still to compare**. If access is denied, [check your Photos permissions](#how-do-i-grant-photos-access-if-i-missed-the-prompt).
4. Click **Back Up Now**, then **Start Backup** to confirm. When it finishes, check **Files exported** and look for the new files in your chosen folder. The result also reports any failed exports.

## What gets backed up?

The app checks the entire Photos library for originals to back up. It saves the photo and video parts of each Live Photo separately and downloads iCloud originals through Photos as needed. Output filenames use a format such as `IMG_0001_20260101T120000.heic`. The timestamp uses the capture time in UTC, or the date added when capture time is unavailable. Original filenames that already contain a timestamp keep it. The app reports items with missing dates, missing original resources, or failed exports.

The first backup scans existing files and builds a SHA-256 index. Scan time depends on the backup size. The app shows the number of files counted, then the number of files compared, the bytes read, and the estimated time remaining for that step. Export progress tracks the number of originals processed.

Later runs reuse the index for unchanged files. The app skips identical file contents even when filenames differ. If distinct files would have the same name, it adds suffixes such as `_dup1` and `_dup2` to the new files.

## Change the backup folder

Click **Choose Backup Folder…**, select or create a folder, and run **Preview**. Manual and scheduled backups use the selected folder. Each folder has its own index, and previously backed-up files stay in their original folder.

## Rename legacy UUID files

Select the folder containing the old backup and click **Rename Legacy UUID Files…**. The app compares those files with the corresponding Photos originals and renames confirmed matches in place using the original filename and timestamp. It reports unmatched files and leaves their names as they are. Switch back to your usual destination when finished.

## Schedule a daily backup (about 3 minutes)

1. Run **Preview** in Photos Backup to confirm that the app can access Photos and the destination. Turn on **Allow Automator Backups**.
2. In Automator, choose **File → New → Calendar Alarm**. Add **Run Shell Script** and choose `/bin/bash` as the shell.
3. Paste the command below and replace the example path with the full path to your copy of `photos-backup.sh`. Change `backup` to `preview` and click **Run**. Check that Photos Backup shows the preview result, then switch the argument back to `backup`.
4. Save the workflow as **Photos Backup**. Automator opens Calendar and creates an event.
5. Open the event in Calendar. Set the start time and choose **Every Day** for **Repeat**. Keep the **Open file** alert that runs the workflow **At time of event**.

```bash
/bin/bash "/path/to/photos-backup/photos-backup.sh" backup
```

Calendar opens Photos Backup at the scheduled time, even if you’ve quit the app. Choose a time when your Mac is awake and signed in and the backup drive is attached. If the drive is unavailable, Photos Backup shows an error. Reconnect it and run a manual backup, or wait for the next scheduled run. [Apple's Automator guide](https://support.apple.com/en-asia/guide/automator/aut7cac58839/mac) · [Calendar alert settings](https://support.apple.com/en-ie/guide/calendar/icl624fd1912/mac)

### Change or stop the schedule

- **Reschedule.** Open the next event in Calendar and change its start time or repeat interval. If prompted, apply the change to that event and future events.
- **Pause.** Turn off **Allow Automator Backups** in Photos Backup. Turn it on again to resume.
- **Cancel.** Select the next event in Calendar and press Delete. Choose to delete all future events, or delete all occurrences if you selected the first event. [Apple's repeating events guide](https://support.apple.com/guide/calendar/set-up-or-delete-a-repeating-event-icl1018/mac)

### Move the launcher or disable an old cron job

Keep `Photos Backup.app` next to `photos-backup.sh`. If you move the project, update the script path in Automator. The launcher uses `photos-backup://preview` and `photos-backup://backup`. Update any workflow that opens an app URL directly.

If you previously scheduled a backup with cron, run `crontab -l` to find it. To disable that job, run `crontab -e`, add `#` at the start of its line, and save. To adjust its time instead, edit the minute and hour fields. For example, `30 20 * * *` runs daily at 20:30.

## Frequently asked questions

### How do I grant Photos access if I missed the prompt?

Open ** → System Settings → Privacy & Security → Photos**. Enable access for **Photos Backup** and choose **Full Access** if macOS offers access levels. Return to Photos Backup and click **Preview** again. If **Preview** is dimmed, choose a backup folder first. [Apple's Photos permissions guide](https://support.apple.com/en-gb/guide/mac-help/mchl244f2895/mac)

### Where is my saved Calendar Alarm, and how do I test it?

Automator saves the alarm named **Photos Backup** at `~/Library/Workflows/Applications/Calendar/Photos Backup.app`. To reopen it in the editor, run this in Terminal:

```bash
open -a /System/Applications/Automator.app "$HOME/Library/Workflows/Applications/Calendar/Photos Backup.app"
```

Click **Run** in the top-right corner of Automator. With the `backup` argument and **Allow Automator Backups** enabled, this requests a real backup.

### Automator opened Photos Backup. How can I tell if it ran?

Check the Photos Backup window for progress, an error, or a fresh timestamp next to **Files exported**. Automator finishes when the launcher hands off the request. If the result shows **Files exported: 0**, check **Already backed up** and look for any reported failures. If the status never changes, check **Allow Automator Backups** and verify that the shell command ends with `backup`.

## Build from source

Install Xcode or Command Line Tools with a macOS 26 SDK or newer. From the repository directory, run:

```bash
bash 'Photos Backup Source/build.sh'
```

The script builds and ad hoc signs `Photos Backup.app` for this Mac. If you used an earlier local build, select your backup folder again, run **Preview** to grant Photos access, and turn **Allow Automator Backups** back on if you use scheduling. The first backup with this build will recreate the index for your selected folder.

## License

[MIT](LICENSE)
