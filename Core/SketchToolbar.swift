import Foundation

/// The Sketchpad's bottom toolbar, in order. The first four are drawing tools (the canvas `tool` index); the rest are
/// one-shot actions.
enum SketchToolbarItem: Int, CaseIterable {
    case pen, marker, eraser, lasso, undo, redo, clear, copy, send, export

    var symbol: String {
        switch self {
        case .pen: return "pencil"
        case .marker: return "highlighter"
        case .eraser: return "eraser"
        case .lasso: return "lasso"
        case .undo: return "arrow.uturn.backward"
        case .redo: return "arrow.uturn.forward"
        case .clear: return "trash"
        case .copy: return "doc.on.doc"
        case .send: return "paperplane"
        case .export: return "square.and.arrow.down"
        }
    }

    var label: String {
        switch self {
        case .pen: return "Pen"
        case .marker: return "Marker"
        case .eraser: return "Eraser"
        case .lasso: return "Lasso"
        case .undo: return "Undo"
        case .redo: return "Redo"
        case .clear: return "Clear"
        case .copy: return "Copy"
        case .send: return "Send to terminal"
        case .export: return "Save PNG + SVG"
        }
    }

    /// Selecting it changes the pen; every other item runs once and leaves the pen as it was.
    var isDrawingTool: Bool { rawValue <= SketchToolbarItem.lasso.rawValue }
}
