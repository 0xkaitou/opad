import SwiftUI
import WebKit

final class WebConsole: NSObject, ObservableObject, WKScriptMessageHandler {
    struct Entry: Identifiable {
        let id: Int
        let timestamp: Date
        let level: String
        let message: String
        var text: String { "\(timestamp.formatted(date:.omitted,time:.standard)) [\(level)] \(message)" }
    }
    @Published private(set) var entries: [Entry] = []
    private var nextID = 0

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let body = message.body as? [String:String],
              let level = body["level"], let text = body["message"],
              ["log","info","debug","warn","error","network"].contains(level) else { return }
        nextID += 1
        if entries.count == 1000 { entries.removeFirst() }
        entries.append(Entry(id:nextID,timestamp:Date(),level:level,message:String(decoding:text.utf8.prefix(2048),as:UTF8.self)))
    }
    func clear() { entries.removeAll() }

    /// Isolated WebKit world holding every OPad message handler and relay script, so pages
    /// (accounts.google.com probes `window.webkit.messageHandlers`) never see them.
    static let world = WKContentWorld.world(name: "opad-internal")

    /// Isolated-world relay: forwards the page hook's string events to the native handler.
    static func relayScript(token: String) -> String {
        """
        (() => {
          const port = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.opadConsole;
          if (!port) return;
          addEventListener('\(token)', e => {
            try { const b = JSON.parse(String(e.detail)); port.postMessage({level:String(b.level),message:String(b.message)}); } catch {}
          }, true);
        })();
        """
    }

    /// Page-world hook (it must wrap the page's console/fetch/XHR). It holds no WebKit handle:
    /// it only dispatches string CustomEvents that the isolated relay forwards.
    static func script(token: String) -> String { scriptTemplate.replacingOccurrences(of: "__TOKEN__", with: token) }

    private static let scriptTemplate = #"""
    (() => {
      const encoder = new TextEncoder(), decoder = new TextDecoder();
      function send(level, value) {
        try { dispatchEvent(new CustomEvent("__TOKEN__", {detail: JSON.stringify({level,message:decoder.decode(encoder.encode(value.slice(0,2048)).subarray(0,2048))})})); } catch {}
      }
      function render(x, depth, seen) {
        if (typeof x === 'string') return x.slice(0,2048);
        if (x == null || typeof x !== 'object') return String(x).slice(0,2048);
        if (x instanceof Error) return String(x.stack || x.message).slice(0,2048);
        if (seen.has(x)) return '[Circular]';
        if (depth === 3) return '[Object]';
        seen.add(x);
        let output = [];
        for (const k of Object.keys(x).slice(0,32)) {
          let d = Object.getOwnPropertyDescriptor(x,k);
          output.push(k+': '+(d && 'value' in d ? render(d.value,depth+1,seen) : '[Accessor]'));
          if (output.join(', ').length > 2048) break;
        }
        seen.delete(x);
        return ('{'+output.join(', ')+'}').slice(0,2048);
      }
      for (const level of ['log','info','warn','error','debug']) {
        const original = console[level];
        console[level] = function(...args) {
          try { send(level,args.slice(0,32).map(x=>render(x,0,new Set())).join(' ')); } catch {}
          return original.apply(this,args);
        };
      }
      addEventListener('error', e=>send('error',e.message || 'Resource error'));
      addEventListener('unhandledrejection', e=>{try{send('error',render(e.reason,0,new Set()))}catch{}});
      function result(method,url,status,start) {
        send(status >= 400 || !status ? 'error':'network',method+' '+url+' '+status+' '+Math.round(performance.now()-start)+' ms');
      }
      const fetchNative = window.fetch;
      window.fetch = function(input,init) {
        const start=performance.now(), promise=fetchNative.apply(this,arguments);
        const method=init?.method || input?.method || 'GET', url=input?.url || String(input);
        promise.then(r=>result(method,url,r.status,start),()=>result(method,url,0,start));
        return promise;
      };
      const open=XMLHttpRequest.prototype.open, run=XMLHttpRequest.prototype.send, requests=new WeakMap();
      XMLHttpRequest.prototype.open=function(method,url,...args) {
        const ret=open.call(this,method,url,...args); requests.set(this,[method,String(url)]); return ret;
      };
      XMLHttpRequest.prototype.send=function(...args) {
        const start=performance.now(), [method,url]=requests.get(this)||['GET',''];
        this.addEventListener('loadend',()=>result(method,url,this.status,start),{once:true});
        return run.apply(this,args);
      };
    })();
    """#
}

struct WebConsoleDrawer: View {
    @ObservedObject var console: WebConsole
    let theme: Theme
    let focused: Bool
    /// R24e f-N1: a new value puts the keyboard back in Filter (after the lock, Menu → Esc, a focus switch).
    var focusRequest = 0
    var onFilterFocus: () -> Void = {}
    /// R24f f-P0-2: Filter resigned (the tile checks whether the page took the keyboard).
    var onFilterEnd: () -> Void = {}
    /// R24h P0-6: the Filter field, for the tile's synchronous keyboard claim.
    var onFilterField: ((UITextField) -> Void)? = nil
    /// R24f P1-1: Filter is a ChromeTextInput so its caret survives a refocus (and it never auto-capitalises).
    @State private var filterCaret = CaretMemory()
    @State private var level = "All"
    @State private var query = ""
    @State private var pinned = true
    @State private var selection: Int?
    private var visible: [WebConsole.Entry] {
        console.entries.filter {
            (level == "All" || $0.level == "error" || (level == "Warn + error" && $0.level == "warn")) &&
            (query.isEmpty || $0.message.localizedCaseInsensitiveContains(query))
        }
    }
    private func copy() {
        let rows = visible
        AppPasteboard.board.string = (rows.first { $0.id == selection }.map { [$0] } ?? rows).map(\.text).joined(separator:"\n")
    }
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:6) {
                Menu(level) { ForEach(["All","Warn + error","Error"],id:\.self) { name in Button(name){ level=name } } }
                ChromeTextInput(placeholder:"Filter",text:$query,theme:theme,size:11,submit:{},
                                onEndEditing:onFilterEnd, autofocus:false, onBeginEditing:onFilterFocus,
                                focusRequest:focusRequest, caret:filterCaret, onField:onFilterField)
                    .accessibilityIdentifier("web-console-filter")
                Button("Copy",action:copy).accessibilityIdentifier("web-console-copy").keyboardShortcut(focused ? KeyboardShortcut("c",modifiers:.command) : nil)
                Button("Clear"){ console.clear(); selection=nil }.accessibilityIdentifier("web-console-clear")
            }.frame(height:24).padding(.horizontal,6)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:3) {
                        ForEach(visible) { row in
                            HStack(alignment:.top,spacing:4) {
                                Text(row.timestamp,style:.time).foregroundStyle(Color(theme.fgMuted))
                                Text(row.message).foregroundStyle(Color(row.level == "error" ? theme.err : row.level == "warn" ? theme.warn : row.level == "network" ? theme.fgMuted : theme.fg))
                            }.frame(maxWidth:.infinity,alignment:.leading)
                            .background(selection == row.id ? Color(theme.borderInactive) : Color.clear)
                            .contentShape(Rectangle()).onTapGesture {selection = selection == row.id ? nil : row.id}.id(row.id)
                        }
                    }.padding(.horizontal,6)
                }.onScrollGeometryChange(for:Bool.self) { g in
                    g.contentSize.height - g.visibleRect.maxY < 20
                } action: { _, end in pinned = end }
                .onChange(of:visible.last?.id) { old, next in
                    if (old == nil || pinned), let next { proxy.scrollTo(next,anchor:.bottom) }
                }
            }
        }.background(Color(theme.surface)).overlay(alignment:.top){Rectangle().fill(Color(theme.borderInactive)).frame(height:1)}
        .font(StockAppearance.font(size:11)).accessibilityElement(children:.contain).accessibilityIdentifier("web-devtools")
    }
}
