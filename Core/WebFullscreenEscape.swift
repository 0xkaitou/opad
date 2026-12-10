import Foundation

/// Esc (and backtick when "grave as Escape" is on) leaves a web page's HTML5 / media fullscreen. iPadOS WebKit presents that in its
/// own window above the shell, so the shell's key routing never sees the key; this is the pure decision plus the exit script.
enum WebFullscreenEscape {
    struct Modifiers: Equatable {
        var shift = false, control = false, option = false, command = false
        var any: Bool { shift || control || option || command }
    }
    enum Key { case escape, grave, other }

    /// True when the key press must exit web fullscreen: only while a web view really is fullscreen, and only unmodified.
    static func shouldExit(key: Key, modifiers: Modifiers, graveAsEscape: Bool, inFullscreen: Bool) -> Bool {
        guard inFullscreen, !modifiers.any else { return false }
        switch key {
        case .escape: return true
        case .grave: return graveAsEscape
        case .other: return false
        }
    }

    /// Standard and webkit-prefixed element fullscreen, plus a fullscreen <video>. Safe (and a no-op) when nothing is fullscreen.
    static let exitScript = """
    (function(){try{
      var d=document;
      if(d.fullscreenElement||d.webkitFullscreenElement||d.webkitCurrentFullScreenElement){
        var f=d.exitFullscreen||d.webkitExitFullscreen||d.webkitCancelFullScreen;
        if(f){f.call(d);}
      }
      var vs=d.querySelectorAll('video');
      for(var i=0;i<vs.length;i++){var v=vs[i];if(v.webkitDisplayingFullscreen&&v.webkitExitFullscreen){v.webkitExitFullscreen();}}
      return true;
    }catch(e){return false;}})()
    """
}
