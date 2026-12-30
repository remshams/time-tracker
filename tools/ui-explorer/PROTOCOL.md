# The driver protocol

A driver is a program that controls one app on one platform. The core starts it, and both exchange JSON files in the
session's folder. Files work for a driver that runs inside another program's process, such as a test runner that uses up
standard input and output.

## The driver's folder

`driver.toml` describes the driver. Relative paths start at its folder.

```toml
build = ["./build"]
run = ["./run"]          # gets the session's folder as its argument and runs until the session is over
programs = ".build"      # the core stops every program from this folder when a session ends
copies = ["./copies"]    # gets the app's path and prints each running copy of the app in a line, see below
other_app = "files"      # the name of the app that `front` can put in front of the tested one
```

If the app has global shortcuts, the core runs `copies` before it starts the driver, and every few seconds while it waits
for a copy to quit. So `copies` must work without the screen and take less than 10 seconds. The core repeats its lines to
the user, for example `process 4711, /Applications/Notes.app/Contents/MacOS/Notes`. No output means that no copy runs.

## A session

1. The core writes `driver.json` and starts `run`:

   ```json
   {"app": "/build/Notes.app", "deadline": 1798123456.5, "supervisor": 4711}
   ```

2. The core writes `command-1.json`, waits for `answer-1.json`, writes `command-2.json`, and so on. Both sides write each
   file under another name first and then rename it, so nobody reads half a file.
3. The driver quits the app and itself when the file `end` appears, when the process `supervisor` is gone, or at
   `deadline`, in seconds since 1970, or null if the session has no limit. `end` holds the reason as text. If the driver didn't check the path of the running
   copy, it leaves that copy alone.

An answer is one of these:

| Answer | Meaning |
| --- | --- |
| `{"result": {…}}` | The command worked. |
| `{"error": "why"}` | The command failed and the driver goes on. |
| `{"fatal": "why"}` | Going on isn't safe. The driver sends no more input and quits, and the session ends. The driver leaves another copy of the app alone, but the system that launched it may stop it, as XCTest does. |

The core ends the session when an answer takes longer than 90 seconds.

## Commands

Each command is an object with an `action` and the fields below. Points and sizes are in the screen's points, from the
top left corner of the main display.

| Action | Fields | Result |
| --- | --- | --- |
| `launch` | `arguments`, `environment`, `alone`, and `video`: the path of an MP4 file to record from now on, or null | `pid` of the app |
| `video` | `video`: the same path | ends the recording and answers once the file is complete |
| `terminate` | | |
| `front` | `other`: true for the other app | `front` |
| `menu` | `items`: the names from the menu bar on | `front` |
| `tree` | | the elements, see below |
| `screenshot` | `path` of a PNG file | |
| `resize` | `size`, and `hook` and `default` from the app's `prepare` script | `front` |
| `click` | `x`, `y`, `button`: `left` or `right`, `count`, `modifiers` | `front` |
| `hover` | `x`, `y` | `front` |
| `drag` | `x`, `y`, and `to`: the point to drop at, as `[x, y]` | `front` |
| `scroll` | `x`, `y`, `dx`, `dy`; a negative `dy` shows what is further down | `front` |
| `key` | `key`: a character or a name below, `modifiers`: `cmd`, `ctrl`, `alt`, `shift`, `background` and `alone` | `front` |
| `type` | `text`, `background` | `front` |
| `status` | | `front`, and `dialog` with the name of the program whose system dialog is in front of the app, if one is |
| `clipboard` | | `text`, if the app copied something in this session. An error if it copied nothing and no longer runs |

The named keys are `return`, `escape`, `tab`, `space`, `backspace`, `delete` for the one that deletes forward, `up`,
`down`, `left`, `right`, `home`, `end`, `pageup` and `pagedown`.

`front` in a result says whether the tested app is in front now. The `front` command answers once the switch is over, or
with `error` if it takes too long. `background` allows keys while it isn't, because they are its global shortcut or its
panel is open. Even then, the driver answers `error` while an app other than the one of `front` is in front, such as
another copy of the tested one. Without `background`, the driver looks right before the input and answers `error` when
another app would get the keys. While a system dialog is in front of the app, the driver answers `key` and `type` with
`error`.

The driver checks both points of a `drag` before it presses the button. It answers `error` when one of them is in another
app or on the desktop, where a drag would move the user's files or leave new ones.

`alone` is true when global shortcuts of the app would reach another copy of it too. If one runs, the driver answers
`launch` with `fatal` before it starts anything, and `key` with `error`. It looks right before it sends the key.

A `video` may show only the tested app, and at most its last minute. A `launch` with `video` replaces an earlier video at
that path. A recording that can't start or fails is no error of `launch`. The driver answers `error` to `video` then.

After `launch`, the driver must compare the program's path of the process it controls with `app`, and answer `fatal` if
they differ. It repeats this before each later command. If the app isn't running any more, that is an `error`, and
`launch` can start it again. The core checks the `pid` from `launch` once more itself.

## Elements

`tree` returns the app's root element. Each element has these fields, and may leave out the empty ones:

```json
{
  "role": "Button", "id": "save", "label": "Save", "title": "", "value": null, "placeholder": "",
  "frame": [100, 200, 60, 24], "disabled": false, "selected": false, "focused": false, "children": []
}
```

Set `focused` on the element that gets the keys. If a container around it claims the focus too, leave the container out.

A window can also have an `order`, its place among the app's windows. A lower number is further in front. The core
refuses to click an element under a window further in front, and lets nothing of a window further back cover it, whatever
its role. An open `Menu` lies above all windows. Windows that the driver can't tell apart share a number. Leave `order`
out if it knows nothing about a window, and for one that lets clicks through, such as a tooltip.

An element without a `frame` isn't shown, such as an item of a closed menu. The core gives a few roles a meaning. What
lies outside its `Window`, `Dialog`, `Sheet` or `ScrollView` isn't visible. A `Sheet`, `Dialog`, `Menu` or `Popover`
covers what lies under it, and a `Sheet` blocks its whole window. `tree` leaves out a nameless `Group`, `Other` or
`Any`. Set `disabled` only where it means something to a user, such as on a button, because the core refuses to click
such an element. Use these names for the same things on another platform.

## Other tools

Tools that generate tests by themselves often talk to a browser or device through a small program. Bombadil's external
driver, for example, sends one JSON message per line and asks for the state and for actions. A wrapper could answer with
`tree` and turn the actions into `click`, `key` and `type`. Nothing here implements that yet.
