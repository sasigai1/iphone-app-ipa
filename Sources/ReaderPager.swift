import UIKit
import SwiftUI

enum PageGeometry {
    static let headerH: CGFloat = 30
    static let footerH: CGFloat = 30

    static func insets(safe: UIEdgeInsets, marginH: CGFloat) -> UIEdgeInsets {
        UIEdgeInsets(top: max(safe.top, 20) + headerH, left: marginH, bottom: max(safe.bottom, 12) + footerH, right: marginH)
    }
}

final class PageDrawView: UIView {
    weak var layout: ChapterLayout?
    var page: Int = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard let l = layout, page >= 0, page < l.glyphRanges.count else { return }
        let g = l.glyphRanges[page]
        guard g.length > 0 else { return }
        l.manager.drawBackground(forGlyphRange: g, at: .zero)
        l.manager.drawGlyphs(forGlyphRange: g, at: .zero)
    }
}

final class PageContentVC: UIViewController {
    let ref: PageRef
    weak var model: ReaderModel?
    private let drawView = PageDrawView()
    private let header = UILabel()
    private let footerLeft = UILabel()
    private let footerRight = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let loadingLabel = UILabel()
    var isPlaceholder = false

    init(ref: PageRef, model: ReaderModel) {
        self.ref = ref
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        guard let m = model else { return }
        let theme = m.theme
        view.backgroundColor = theme.bg
        let sub = theme.text.withAlphaComponent(0.5)
        header.font = .systemFont(ofSize: 12)
        header.textColor = sub
        footerLeft.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        footerLeft.textColor = sub
        footerRight.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        footerRight.textColor = sub
        footerRight.textAlignment = .right
        loadingLabel.font = .systemFont(ofSize: 14)
        loadingLabel.textColor = sub
        loadingLabel.textAlignment = .center
        loadingLabel.text = "正在加载章节…"
        spinner.color = sub
        [drawView, header, footerLeft, footerRight, spinner, loadingLabel].forEach { view.addSubview($0) }
        configure()
    }

    func configure() {
        guard let m = model else { return }
        let ch = ref.chapter
        header.text = ch < m.chapters.count ? m.chapters[ch].title : m.book.name
        if let l = m.layouts[ch] {
            isPlaceholder = false
            let p = ref.page < 0 || ref.page >= l.pageCount ? l.pageCount - 1 : ref.page
            drawView.layout = l
            drawView.page = p
            drawView.isHidden = false
            spinner.stopAnimating()
            loadingLabel.isHidden = true
            if m.config.showFooter {
                footerLeft.text = "\(p + 1)/\(l.pageCount)"
                let total = max(m.chapters.count, 1)
                let prog = (Double(ch) + Double(p + 1) / Double(max(l.pageCount, 1))) / Double(total) * 100
                let f = DateFormatter(); f.dateFormat = "HH:mm"
                UIDevice.current.isBatteryMonitoringEnabled = true
                let bat = UIDevice.current.batteryLevel
                let batText = bat >= 0 ? "  电量 \(Int(bat * 100))%" : ""
                footerRight.text = String(format: "%.1f%%  ", prog) + f.string(from: Date()) + batText
            } else {
                footerLeft.text = nil
                footerRight.text = nil
            }
            drawView.setNeedsDisplay()
        } else {
            isPlaceholder = true
            drawView.isHidden = true
            spinner.startAnimating()
            loadingLabel.isHidden = false
            footerLeft.text = nil
            footerRight.text = nil
            m.ensureLoadedAsync(ch)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let m = model else { return }
        let safe = view.window?.safeAreaInsets ?? view.safeAreaInsets
        let ins = PageGeometry.insets(safe: safe, marginH: CGFloat(m.config.marginH))
        let b = view.bounds
        drawView.frame = CGRect(x: ins.left, y: ins.top, width: b.width - ins.left - ins.right, height: b.height - ins.top - ins.bottom + 2)
        header.frame = CGRect(x: ins.left, y: ins.top - PageGeometry.headerH + 4, width: b.width - ins.left - ins.right, height: 18)
        let fy = b.height - ins.bottom + 10
        footerLeft.frame = CGRect(x: ins.left, y: fy, width: 80, height: 16)
        footerRight.frame = CGRect(x: ins.left + 80, y: fy, width: b.width - ins.left - ins.right - 80, height: 16)
        spinner.center = CGPoint(x: b.midX, y: b.midY - 14)
        loadingLabel.frame = CGRect(x: 0, y: b.midY + 4, width: b.width, height: 20)
    }
}

final class ReaderPagerController: UIViewController, UIPageViewControllerDataSource, UIPageViewControllerDelegate, UIGestureRecognizerDelegate {
    let model: ReaderModel
    let mode: PageMode
    private var pvc: UIPageViewController!
    private var animating = false

    init(model: ReaderModel, mode: PageMode) {
        self.model = model
        self.mode = mode
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = model.theme.bg
        let style: UIPageViewController.TransitionStyle = mode == .curl ? .pageCurl : .scroll
        var opts: [UIPageViewController.OptionsKey: Any] = [:]
        if mode == .curl { opts[.spineLocation] = NSNumber(value: UIPageViewController.SpineLocation.min.rawValue) } else { opts[.interPageSpacing] = 0 }
        pvc = UIPageViewController(transitionStyle: style, navigationOrientation: .horizontal, options: opts)
        pvc.dataSource = self
        pvc.delegate = self
        pvc.isDoubleSided = false
        addChild(pvc)
        view.addSubview(pvc.view)
        pvc.view.frame = view.bounds
        pvc.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        pvc.didMove(toParent: self)
        for g in pvc.gestureRecognizers where g is UITapGestureRecognizer { g.isEnabled = false }

        let tap = UITapGestureRecognizer(target: self, action: #selector(onTap(_:)))
        tap.delegate = self
        view.addGestureRecognizer(tap)

        model.onJump = { [weak self] ref in self?.show(ref) }
        model.onChapterReady = { [weak self] ch in self?.chapterReady(ch) }
        model.onTurn = { [weak self] fwd in self?.turn(fwd) }
        show(model.current)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.window?.safeAreaInsets ?? view.safeAreaInsets
        let ins = PageGeometry.insets(safe: safe, marginH: CGFloat(model.config.marginH))
        let size = CGSize(width: view.bounds.width - ins.left - ins.right, height: view.bounds.height - ins.top - ins.bottom)
        if size.width > 50 && size.height > 50 { model.setPageSize(size) }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        view.setNeedsLayout()
    }

    private func make(_ ref: PageRef) -> PageContentVC {
        PageContentVC(ref: model.resolve(ref), model: model)
    }

    func show(_ ref: PageRef) {
        view.backgroundColor = model.theme.bg
        pvc.setViewControllers([make(ref)], direction: .forward, animated: false)
    }

    private func chapterReady(_ ch: Int) {
        guard let cur = pvc.viewControllers?.first as? PageContentVC else { return }
        if cur.ref.chapter == ch && cur.isPlaceholder {
            let r = model.resolve(cur.ref)
            pvc.setViewControllers([make(r)], direction: .forward, animated: false)
            model.didShow(r)
        }
    }

    func turn(_ forward: Bool) {
        guard !animating, let cur = pvc.viewControllers?.first as? PageContentVC else { return }
        guard model.isReady(cur.ref.chapter) else { return }
        let r = model.resolve(cur.ref)
        guard let target = forward ? model.next(of: r) : model.prev(of: r) else { return }
        let vc = make(target)
        let animated = mode != .none
        animating = animated
        pvc.setViewControllers([vc], direction: forward ? .forward : .reverse, animated: animated) { [weak self] _ in
            self?.animating = false
        }
        model.didShow(vc.ref)
    }

    @objc private func onTap(_ g: UITapGestureRecognizer) {
        if model.showMenu { model.showMenu = false; return }
        let p = g.location(in: view)
        let w = view.bounds.width
        if p.x < w * 0.3 {
            turn(model.config.tapLeftNext)
        } else if p.x > w * 0.7 {
            turn(true)
        } else {
            model.showMenu = true
        }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    // MARK: data source

    func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? {
        guard let vc = viewController as? PageContentVC, model.isReady(vc.ref.chapter) else { return nil }
        guard let r = model.prev(of: model.resolve(vc.ref)) else { return nil }
        return make(r)
    }

    func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? {
        guard let vc = viewController as? PageContentVC, model.isReady(vc.ref.chapter) else { return nil }
        guard let r = model.next(of: model.resolve(vc.ref)) else { return nil }
        return make(r)
    }

    func pageViewController(_ pageViewController: UIPageViewController, didFinishAnimating finished: Bool, previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
        if completed, let vc = pageViewController.viewControllers?.first as? PageContentVC {
            model.didShow(vc.ref)
        }
    }

    func pageViewController(_ pageViewController: UIPageViewController, spineLocationFor orientation: UIInterfaceOrientation) -> UIPageViewController.SpineLocation {
        pageViewController.isDoubleSided = false
        return .min
    }
}

struct PagerView: UIViewControllerRepresentable {
    let model: ReaderModel
    let mode: PageMode
    func makeUIViewController(context: Context) -> ReaderPagerController {
        ReaderPagerController(model: model, mode: mode)
    }
    func updateUIViewController(_ vc: ReaderPagerController, context: Context) {}
}
