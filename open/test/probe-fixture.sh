# SPDX-License-Identifier: GPL-2.0-or-later
# Sample files and made-up apps for the opener's checks. Sourced with the
# folder to fill as $1. Nothing here is a real document or a real app: each
# app is a script that writes what it was asked to open into $1/opened.
fixture=$1
mkdir -p "$fixture/home/Documents" "$fixture/data/applications" "$fixture/home/.config"
(
    cd "$fixture/home/Documents"
    printf 'PK\003\004sample' >Budget.docx
    printf 'PK\003\004sample' >Plan.xlsx
    printf 'PK\003\004sample' >Slides.pptx
    printf 'Sample notes\n' >notes.txt
    printf 'a,b\n1,2\n' >table.csv
    printf '<svg xmlns="http://www.w3.org/2000/svg"/>' >logo.svg
    printf 'MZ\220\000' >setup.exe
    head -c 64 /dev/urandom >mystery
    : >empty
    printf '{\\rtf1 Sample}' >letter.rtf
    printf '#!/bin/sh\necho sample\n' >run.sh
    printf 'AC1027sample' >plan.dwg
    printf 'gimp xcf file\0' >art.xcf
    printf 'ID3\003' >song.mp3
    printf '0\2460\262u\216f\317' >old.wma
    printf '<mxfile host="sample"><diagram/></mxfile>' >chart.drawio
)
app() {
    cat >"$fixture/data/applications/$1.desktop" <<ENTRY
[Desktop Entry]
Type=Application
Name=$2
Exec=$fixture/data/record $1 %F
MimeType=$3
ENTRY
    # The index update-desktop-database would write.
    local kind
    for kind in ${3//;/ }; do echo "$kind=$1.desktop;" >>"$fixture/data/applications/mimeinfo.cache"; done
}
echo '[MIME Cache]' >"$fixture/data/applications/mimeinfo.cache"
cat >"$fixture/data/record" <<RECORD
#!/bin/sh
echo "\$@" >>"$fixture/opened"
RECORD
chmod 755 "$fixture/data/record"
app org.lumenstep.editor Editor 'text/plain;text/markdown;'
app org.lumenstep.files Files 'inode/directory;application/zip;'
app org.lumenstep.music Listen 'audio/mpeg;'
export HOME="$fixture/home" XDG_DATA_HOME="$fixture/home/.local/share" XDG_CONFIG_HOME="$fixture/home/.config"
export XDG_DATA_DIRS="$fixture/data:/usr/share" XDG_CACHE_HOME="$fixture/home/.cache"
