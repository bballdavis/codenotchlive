---
title: Codenotch on your computer
description: How CodeNotchLive builds on Codenotch, and how to move it to a newer one.
---

CodeNotchLive doesn't read any provider itself. The computer does, in
[Codenotch](https://github.com/vinzdg/codenotch), and serves its readings over
Codenotch's Phone Link. This repository holds what runs off the computer: the
iPhone app and the relay.

## The `codenotch` submodule

`codenotch/` is a Git submodule pinned to one Codenotch commit. The iPhone
app compiles a small set of its files so the rings look exactly like the
computer's: Phone Link's wire types and crypto, ring arcs and colours, percentage
formatting, provider glyphs and the notch shapes. `iOS/project.yml` lists
them.

Clone with the submodule:

```sh
git clone --recurse-submodules https://github.com/bballdavis/codenotchlive.git
# or, in an existing clone
git submodule update --init
```

## Which Codenotch the computer runs

:::note
Phone Link is in Codenotch for Mac today. Codenotch's Windows and Linux app doesn't have it yet, so for now the computer has to be a Mac.
:::

The iPhone app reads Phone Link fields that are newer than the latest
Codenotch release: per-provider detail, pace, ring settings, and the
snapshot revision the relay watches to deliver changes within a second. Until upstream Codenotch
ships them, the submodule points at
[bballdavis/codenotch](https://github.com/bballdavis/codenotch), a fork that
carries only those Phone Link changes, and the computer runs a build of it:

```sh
make -C codenotch build
```

Once upstream releases them, the submodule moves to
[vinzdg/codenotch](https://github.com/vinzdg/codenotch) and any Codenotch
release works on the computer.

## Move to a newer Codenotch

```sh
cd codenotch
git fetch origin
git checkout <commit or tag>
cd ..
xcodegen generate --spec iOS/project.yml   # then run the iPhone tests
git commit -am "build: Codenotch <version>"
```

Check the snapshot fields and the ring appearance against the computer, and open
the pull request into `dev` like any other change.
