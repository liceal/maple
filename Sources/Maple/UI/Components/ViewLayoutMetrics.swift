import AppKit

/// 全应用四种文件视图（列表 / 分栏 / 图标 / 画廊）的统一视觉度量规范。
///
/// 设计原则：
/// 1. 严格对标本机 macOS 访达（`StandardViewSettings` / `StandardViewOptions`）与 Retina 实测值；
/// 2. 作为底层无依赖的纯设计 Token，四个视图组件仅单向下游依赖本文件，彼此完全独立、零横向耦合；
/// 3. 日常微调视觉时只需修改本文件对应常量，配合 `swift run Maple` 即可 2 秒内预览变化。
enum ViewLayoutMetrics {

    /// 列表与分栏共用的「行内元素」规范（图标、字号、间距、垂直居中）
    enum Row {
        /// 默认行内图标尺寸（访达实测 16pt）
        static let defaultIconSize: CGFloat = 16
        /// 文件名与辅助列字号（访达 `ExtendedListViewSettingsV2` & `ColumnViewOptions` 均为 13pt）
        static let fontSize: CGFloat = 13
        /// 图标框右沿到文件名的代码间距（叠加上系统图标自带透明右边距后与访达一致）
        static let iconTextGap: CGFloat = 1
        /// 大图标（≥24pt）时图标框右沿到文件名的间距
        static let largeIconTextGap: CGFloat = 1
        /// 文字垂直微调（负值上移，消除 0.5pt 视觉偏下，与访达 +0.0px 光学居中对齐）
        static let textVerticalOffset: CGFloat = -0.5

        static func textGap(for iconSize: CGFloat) -> CGFloat {
            iconSize >= 24 ? largeIconTextGap : iconTextGap
        }
    }

    /// 列表视图（List View）专属规范
    enum List {
        /// 行高附加留白：行高 = iconSize + rowVerticalPadding（默认 16 + 4 = 20pt，与访达 40px@2x 一致）
        static let rowVerticalPadding: CGFloat = 4
        /// 最小行高
        static let minRowHeight: CGFloat = 20
        /// 展开三角右侧到图标左沿的偏移（实绘三角到图标间距约 5.5pt 与访达一致）
        static let rowIconInset: CGFloat = 1
        /// 列表右侧边距
        static let trailingInset: CGFloat = 12

        static func rowHeight(for iconSize: CGFloat) -> CGFloat {
            max(minRowHeight, iconSize + rowVerticalPadding)
        }
    }

    /// 分栏视图（Column View）专属规范
    enum Column {
        /// 分栏默认行高（对齐访达，不再与 20pt 列表视图产生大幅视觉跳变）
        static let rowHeight: CGFloat = 22
        /// 分栏默认列宽（访达 `ColumnViewOptions.ColumnWidth = 245`）
        static let defaultColumnWidth: CGFloat = 245
        /// 单元格左侧图标起点
        static let iconLeadingInset: CGFloat = 9
        /// 单元格右侧边距
        static let trailingMargin: CGFloat = 14
        /// 文件夹展开箭头宽度与间距
        static let chevronWidth: CGFloat = 13
        static let chevronGap: CGFloat = 6
    }

    /// 图标视图（Icon View）专属规范
    enum Icon {
        /// 默认图标尺寸（访达 `IconViewSettings.iconSize = 64`）
        static let defaultIconSize: CGFloat = 64
        /// 文件名字号（访达 `IconViewSettings.textSize = 12`）
        static let fontSize: CGFloat = 12
        /// 网格列间距与行间距
        static let interitemSpacing: CGFloat = 12
        static let lineSpacing: CGFloat = 12
        /// 画布四周留白
        static let sectionInset = NSEdgeInsets(top: 14, left: 16, bottom: 16, right: 16)

        static func itemSize(for iconSize: CGFloat) -> NSSize {
            NSSize(width: max(76, iconSize + 28), height: iconSize + 44)
        }
    }

    /// 画廊视图（Gallery View）专属规范
    enum Gallery {
        /// 底部缩略图条默认尺寸（访达 `GalleryViewSettings.iconSize = 48`）
        static let defaultThumbnailSize: CGFloat = 48
        /// 缩略图尺寸可调范围
        static let minThumbnailSize: CGFloat = 44
        static let maxThumbnailSize: CGFloat = 96
        /// 缩略图间距与四周留白
        static let itemSpacing: CGFloat = 8
        static let sectionInset = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 16)
        /// 预览区底部文件名字号
        static let captionFontSize: CGFloat = 12.5
        /// 多选提示字号
        static let multiSelectFontSize: CGFloat = 13
    }
}
