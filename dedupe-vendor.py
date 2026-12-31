#!/usr/bin/env python3
#
# SPDX-FileCopyrightText: Paranoid Android
# SPDX-License-Identifier: Apache-2.0
#
# Drop blobs from vendor/oneplus/benz that AOSPA already ships in
# vendor/qcom/common, and point its Soong imports at AOSPA's paths.
# Rerun after regenerating the vendor makefiles. Idempotent.

import glob
import hashlib
import os
import re
import sys

os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), '../../..'))
VENDOR = 'vendor/oneplus/benz'
SHARED = [f'vendor/qcom/common/system/{c}' for c in
          ('audio', 'av', 'bt', 'display', 'perf', 'telephony', 'wfd')] + \
         ['vendor/qcom/common/vendor/perf', 'vendor/qcom/common/vendor/wlan',
          'vendor/qcom/common/vendor/display']
IMPORTS = ['device/oneplus/benz', 'device/qcom/common/vendor/telephony', 'hardware/oplus', 'hardware/pixelworks/interfaces',
           'hardware/qcom/wlan/qcwcn'] + SHARED
# HIDL interfaces AOSPA builds from source, vendor variant included.
SOURCE = ['vendor.qti.hardware.fm@1.0']
BLOCK = re.compile(r'^(\w+) \{\n(.*?)^\}\n\n?', re.S | re.M)


def info(body):
    name = re.search(r'^\s+name: "([^"]+)"', body, re.M)
    part = next((p for p in ('soc_specific', 'device_specific', 'system_ext_specific',
                             'product_specific') if f'{p}: true' in body), 'system')
    return (name[1], part) if name else None


def dests(text):
    return set(re.findall(r':(\$\(TARGET_COPY_OUT_\w+\)/\S+)', text))


shared, shared_dests = {}, set()
for d in SHARED:
    for m in BLOCK.finditer(open(f'{d}/Android.bp').read()):
        if i := info(m[2]):
            shared[i[0]] = i[1]
    for f in glob.glob(f'{d}/*-vendor.mk'):
        shared_dests |= dests(open(f).read())

removed, mismatched = [], []


def drop(m):
    if m[1] == 'soong_namespace':
        lines = ''.join(f'        "{i}",\n' for i in IMPORTS)
        return f'soong_namespace {{\n    imports: [\n{lines}    ],\n}}\n\n'
    i = info(m[2])
    if i and i[0].removesuffix('_vendor') in SOURCE:
        removed.append(i[0])
        return ''
    if i and i[1] == 'soc_specific' and shared.get(f'{i[0]}_vendor') == i[1]:
        mismatched.append(i[0])
        return m[0]
    if i and i[0] in shared:
        if shared[i[0]] == i[1]:
            removed.append(i[0])
            return ''
        mismatched.append(i[0])
    return m[0]


def suffix(m):
    # Vendor copy of a lib AOSPA ships in system_ext/product: use AOSPA's
    # <name>_vendor naming so both can be exported to Make.
    text = m[0]
    if not re.search(r'(soc|device)_specific: true', m[2]):
        return text
    i = info(m[2])
    for lib in mismatched:
        text = text.replace(f'"{lib}",', f'"{lib}_vendor",')
        if i and i[0] == lib:
            if f'{lib}_vendor' in shared:
                return ''
            text = re.sub(r'(    name: "[^"]+_vendor",\n)(?!    stem)',
                          lambda n: f'{n[1]}    stem: "{lib}",\n', text, count=1)
    return text


bp = f'{VENDOR}/Android.bp'
text = BLOCK.sub(drop, open(bp).read())
text = BLOCK.sub(suffix, text)
for lib in SOURCE:
    text = text.replace(f'"{lib}_vendor"', f'"{lib}"')
text = text.replace('CneApp.libvndfwk_detect_jni.qti_vendor_symlink', 'CneApp.libvndfwk_detect_jni.qti_symlink')
open(bp, 'w').write(text.rstrip('\n') + '\n')

mk = f'{VENDOR}/benz-vendor.mk'
out, copies = [], []
gone = set(removed)
for line in open(mk):
    pkg = line.strip().rstrip('\\').strip()
    if pkg in mismatched:
        line = line.replace(pkg, f'{pkg}_vendor')
    d = dests(line)
    if d & shared_dests:
        copies += d
    elif line.strip().rstrip('\\').strip() in gone:
        continue
    else:
        out.append(line)
        continue
# A removed last entry leaves a dangling continuation before a blank line.
text = re.sub(r' \\\n(?=\n|\Z)', '\n', ''.join(out))
open(mk, 'w').write(text)
print(f'removed {len(removed)} modules, {len(copies)} copy rules')
print(f'suffixed {len(mismatched)} vendor libs')

# LineageOS's sha1-checking radio macro does not exist in AOSPA, where make
# silently drops the call. Check the images here and use AOSP's macro.
RADIO_MK = 'vendor/oneplus/benz/Android.mk'
RADIO = re.compile(r'add-radio-file-sha1-checked,([^,)]+),([0-9a-f]{40})\)')


def radio(m):
    with open(os.path.join(os.path.dirname(RADIO_MK), m[1]), 'rb') as f:
        if hashlib.file_digest(f, 'sha1').hexdigest() != m[2]:
            sys.exit(f'{m[1]}: sha1 mismatch')
    return f'add-radio-file,{m[1]})'


with open(RADIO_MK) as f:
    mk = f.read()
mk, count = RADIO.subn(radio, mk)
with open(RADIO_MK, 'w') as f:
    f.write(mk)
print(f'converted {count} radio images')
