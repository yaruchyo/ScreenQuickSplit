"""Start and stop only a test share opened by this invocation."""

import subprocess
from contextlib import contextmanager

from tools.experiments.desktop import ax, layout, wait


def sharing():
    return "zoom share statusbar window" in ax("zoom.us", "get name of windows")


def require_idle():
    if sharing() or "Zoom Meeting" not in ax("zoom.us", "get name of windows"):
        raise RuntimeError("Expected an idle Zoom test meeting")
    if ax("zoom.us", 'exists window "Share screen window"') != "false":
        raise RuntimeError("Close the existing Zoom picker before testing")


def capture_pid():
    if not sharing():
        raise RuntimeError("Zoom is not sharing")
    return int(subprocess.check_output(["pgrep", "-x", "CptHost"], text=True, timeout=3))


def select_screen(number):
    # Restrict the search to the picker and require exactly one whole-screen option.
    script = """var p=Application('System Events').processes.byName('zoom.us');
    var w=p.windows.byName('Share screen window'),found=[];
    function visit(x,depth){
      if(x.role()==='AXButton' && x.description()==='Desktop NUMBER, share entire screen')
        found.push(x);
      if(depth>0)x.uiElements().forEach(function(c){visit(c,depth-1)})
    }
    visit(w,9);
    if(found.length!==1)throw Error('No unique desktop option');
    found[0].actions.byName('AXPress').perform();"""
    subprocess.run(
        ["osascript", "-l", "JavaScript", "-e", script.replace("NUMBER", str(int(number)))],
        check=True,
        timeout=12,
    )


@contextmanager
def share(tool, screen):
    require_idle()
    pid = ax("zoom.us", "get unix id")
    picker = 'window "Share screen window"'
    button = f'(first button of {picker} whose description is "Share - Desktop {screen["number"]}")'
    started = False
    try:
        ax(
            "zoom.us",
            'click menu item "Start share" of menu 1 of menu bar item "Meeting" of menu bar 1',
        )
        wait(lambda: ax("zoom.us", f"exists {picker}") == "true")
        select_screen(screen["number"])
        wait(lambda: ax("zoom.us", f"exists {button}") == "true")
        if layout(tool) != screen or sharing() or ax("zoom.us", "get unix id") != pid:
            raise RuntimeError("Layout or Zoom session changed before share")
        ax("zoom.us", f"click {button}")
        started = True
        wait(sharing)
        host = capture_pid()
        wait(
            lambda: (
                subprocess.run(
                    [tool, "preflight", str(host)], stderr=subprocess.DEVNULL, timeout=5
                ).returncode
                == 0
            ),
            5,
        )
        yield host
    finally:
        if ax("zoom.us", "get unix id") != pid:
            raise RuntimeError("Zoom restarted; verify sharing")
        if started and sharing():
            ax(
                "zoom.us",
                'click (first button of window "zoom share statusbar window" '
                'whose description is "Stop share")',
            )
            wait(lambda: not sharing())
        if ax("zoom.us", f"exists {picker}") == "true":
            ax("zoom.us", f'click (first button of {picker} whose description is "close button")')
            wait(lambda: ax("zoom.us", f"exists {picker}") == "false")
