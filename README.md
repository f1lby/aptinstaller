# Kali Linux App Build Script

# A tool to streamline / automate application install for Kali Linux with over 145 useful software packages.
# This tool uses the APT tool.
# Whilst Kali comes with a good suite of software, this installer adds in applications that I have found necessary at some time or another when performing penetration testing / security auditing.
# It also automatically updates Kali with the latest patches.

### ** Written by F1lby **
Version 2.01
Updated 29 December 2026<br>
<b><i>146</i></b> packages are included in the <i>aptpackages.txt</i> file.</b>

Usage Notes:

1) Ensure the file <i>aptinstaller.sh</i> is made executable. This can be done by running the command <i>chmod +x aptinstaller.sh</i>

2) Ensure the supporting file <i>aptpackages.txt</i> is present (this is the reference file for all package names that will be installed. You can amend this to suit your needs.
3) Run the script using the following command line syntax<br>
<i>./aptinstaller.sh</i><br>
<b>or as root</b><br>
<i>sudo ./aptinstaller.sh</i>

Note, try <i>aptinstaller.sh -d</i> to disable power saving settings. Turns off the screensaver, no more suspend when idle and set solid black background instead of wallpaper.

WARNING - this means the screen no longer locks on inactivity which could result in unauthorised access! LOCK YOUR SCREEN BY HAND. It also only works with XFCE and only for the current user.

Also add <i>aptinstaller.sh -n</i> to NOT install Chrome and Edge

<br><br><br>
Latest updates to this distro include;<br>
Minor bug fixes
Install of Chrome & Edge browsers

<br><br>
https://www.youtube.com/f1lby

<br><br><br>
Disclaimer; No warranty is given for any inaccuracies, loss of service or otherwise. My hovercraft is full of eels.
<br><br>









