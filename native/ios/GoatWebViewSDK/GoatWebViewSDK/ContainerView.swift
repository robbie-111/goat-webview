import UIKit

// MARK: - ContainerView

/// 폴백 화면과 웹뷰를 겹쳐 담는 컨테이너. `setVisibility`와 Unity 래퍼의 `goatwebview_set_frame`은 이 뷰에 적용한다.
/// 위쪽 safe area(상태바·노치) 중 컨테이너와 겹치는 부분은 띠 색과 상관없이 항상 비우고, 상단 띠를 켜면 그 영역을 칠한다.
/// 좌우 safe area는 노치 쪽만 피하고 반대쪽은 채우며(Android가 컷아웃만 피하는 것과 같음), 아래(홈 인디케이터) 뒤는 폴백 화면과 웹뷰가 채운다.
/// safe area와 겹치지 않는 팝업형 컨테이너는 inset이 0이므로 줄이지 않는다(Android webview-sdk, goat와 같음).
/// 폴백 화면과 웹뷰는 `contentView`(웹 콘텐츠 영역)에 담는다. `cornerRadii`를 주면 `contentView`만 둥글게 자르고
/// 상단 띠와 컨테이너는 자르지 않으므로, 풀스크린에서도 상태바 아래 웹 모서리가 둥글게 보인다.
final class ContainerView: UIView {
    /// 모서리별 반경(pt). 0이면 각진 모서리다.
    struct CornerRadii: Equatable {
        var topLeft: CGFloat = 0
        var topRight: CGFloat = 0
        var bottomLeft: CGFloat = 0
        var bottomRight: CGFloat = 0

        var isUniform: Bool {
            topLeft == topRight && topLeft == bottomLeft && topLeft == bottomRight
        }
    }

    let statusBarView = UIView()
    /// 폴백 화면과 웹뷰를 담는 웹 콘텐츠 영역. safe area를 피해 배치하며 모서리 라운딩은 이 뷰를 자른다.
    let contentView = UIView()
    private let cornerMaskLayer = CAShapeLayer()

    var cornerRadii = CornerRadii() {
        didSet {
            setNeedsLayout()
        }
    }

    var statusBarColor: UIColor? {
        didSet {
            statusBarView.backgroundColor = statusBarColor
            statusBarView.isHidden = statusBarColor == nil
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        statusBarView.isHidden = true
        addSubview(contentView)
        addSubview(statusBarView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let insets = safeAreaInsets
        let top = min(insets.top, bounds.height)
        let side = ContainerView.sideInsets(insets, orientation: window?.windowScene?.interfaceOrientation ?? .unknown)
        statusBarView.frame = CGRect(x: 0, y: 0, width: bounds.width, height: top)
        contentView.frame = CGRect(x: side.left, y: top,
                                   width: max(bounds.width - side.left - side.right, 0),
                                   height: bounds.height - top)
        updateCornerMask()
    }

    /// 가로 모드에서 UIKit은 노치 양쪽에 같은 inset을 준다. Android(컷아웃만 피함)처럼 노치 쪽만 비우고 반대쪽은 채운다.
    /// landscapeLeft는 홈 버튼이 왼쪽(노치 오른쪽), landscapeRight는 홈 버튼이 오른쪽(노치 왼쪽)이다.
    static func sideInsets(_ insets: UIEdgeInsets, orientation: UIInterfaceOrientation) -> (left: CGFloat, right: CGFloat) {
        switch orientation {
        case .landscapeLeft: return (0, insets.right)
        case .landscapeRight: return (insets.left, 0)
        default: return (insets.left, insets.right)
        }
    }

    // 웹 콘텐츠 영역을 자른다. 네 값이 같으면 레이어 속성만으로, 다르면 모서리별 원호로 만든 마스크로 자른다.
    private func updateCornerMask() {
        let radii = cornerRadii
        let contentLayer = contentView.layer
        if radii.isUniform {
            contentLayer.mask = nil
            contentLayer.cornerRadius = min(radii.topLeft, min(contentView.bounds.width, contentView.bounds.height) / 2)
            contentLayer.masksToBounds = radii.topLeft > 0
            return
        }
        contentLayer.cornerRadius = 0
        contentLayer.masksToBounds = false
        // 뷰에 붙지 않은 마스크 레이어는 속성을 바꾸면 암시적으로 애니메이션되므로 크기 변경을 바로 따라가게 끈다.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cornerMaskLayer.frame = contentView.bounds
        cornerMaskLayer.path = ContainerView.roundedPath(in: contentView.bounds, radii: radii).cgPath
        CATransaction.commit()
        contentLayer.mask = cornerMaskLayer
    }

    /// 모서리마다 반경이 다른 사각형. 반경은 짧은 변의 절반을 넘지 않는다.
    static func roundedPath(in rect: CGRect, radii: CornerRadii) -> UIBezierPath {
        let limit = min(rect.width, rect.height) / 2
        let topLeft = min(radii.topLeft, limit)
        let topRight = min(radii.topRight, limit)
        let bottomLeft = min(radii.bottomLeft, limit)
        let bottomRight = min(radii.bottomRight, limit)
        let path = UIBezierPath()
        path.move(to: CGPoint(x: rect.minX + topLeft, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - topRight, y: rect.minY))
        path.addArc(withCenter: CGPoint(x: rect.maxX - topRight, y: rect.minY + topRight), radius: topRight,
                    startAngle: -.pi / 2, endAngle: 0, clockwise: true)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - bottomRight))
        path.addArc(withCenter: CGPoint(x: rect.maxX - bottomRight, y: rect.maxY - bottomRight), radius: bottomRight,
                    startAngle: 0, endAngle: .pi / 2, clockwise: true)
        path.addLine(to: CGPoint(x: rect.minX + bottomLeft, y: rect.maxY))
        path.addArc(withCenter: CGPoint(x: rect.minX + bottomLeft, y: rect.maxY - bottomLeft), radius: bottomLeft,
                    startAngle: .pi / 2, endAngle: .pi, clockwise: true)
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + topLeft))
        path.addArc(withCenter: CGPoint(x: rect.minX + topLeft, y: rect.minY + topLeft), radius: topLeft,
                    startAngle: .pi, endAngle: 3 * .pi / 2, clockwise: true)
        path.close()
        return path
    }
}
