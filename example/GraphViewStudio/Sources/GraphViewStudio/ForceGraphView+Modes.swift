import AppKit

/// One group's blob in view coordinates: its curved outline, the same flattened for filling, and its group.
struct GroupBlob {
    let group: Int
    let path: CGPath
    let polygon: [CGPoint]
    let boundingBox: CGRect
}

/// The blobs of the last Groups frame and what they were made from.
struct GroupBlobCache {
    let pointsByGroup: [[CGPoint]]
    let padding: CGFloat
    let blobs: [GroupBlob]

    /// A blob per group of three nodes or more, in group order, around the group's core (see ``ForceGraphGeometry/blobCore(_:)``).
    static func blobs(pointsByGroup: [[CGPoint]], padding: CGFloat) -> [GroupBlob] {
        var blobs: [GroupBlob] = []
        for (group, points) in pointsByGroup.enumerated() where points.count >= 3 {
            let core = ForceGraphGeometry.blobCore(points)
            guard core.count >= 3 else { continue }
            let path = ForceGraphGeometry.blobPath(around: core, padding: padding)
            blobs.append(GroupBlob(group: group, path: path, polygon: ForceGraphGeometry.flattened(path, tolerance: 0.2),
                                   boundingBox: path.boundingBox))
        }
        return blobs
    }
}

/// Per-frame screen geometry of the graph in the current mode.
struct ForceGraphScreen {
    var points: [NSPoint]
    var sizes: [CGFloat]
    var visible: [Bool]
    var depths: [Double] = []
    var scales: [Double] = []
}

extension ForceGraphView {
    // MARK: Mode switching

    func setMode(_ newMode: ForceGraphMode) {
        guard newMode != mode else { return }
        let previous = mode
        mode = newMode
        var settings = model.settings
        settings.separateGroups = newMode == .groups
        if settings != model.settings {
            model.settings = settings
            radii = model.radii
            simulation.reheat(0.8)
            needsInitialFit = true
        }
        if previous == .local || newMode == .local {
            updateLocalPin()
            simulation.reheat(0.5)
            needsInitialFit = true
        }
        if newMode == .threeD {
            pan3D = .zero
            depthCache = []
            fit3D()
        } else if previous == .threeD {
            fitAll()
        }
        if newMode == .history, let timeline, timelineTime < timeline.range.lowerBound || timelineTime > timeline.range.upperBound {
            timelineTime = timeline.range.upperBound
        }
        if newMode != .history { isPlayingTimeline = false }
        applyModeChrome()
        updateAnimation()
        updateStats()
        needsDisplay = true
    }

    func setTimeline(_ timeline: ForceGraphTimeline?) {
        self.timeline = timeline
        timelineTime = timeline?.range.upperBound ?? 0
        isPlayingTimeline = false
        rebuildHistoryChrome()
        needsDisplay = true
    }

    func applyModeChrome() {
        localPanel.isHidden = mode != .local
        groupsPanel.isHidden = mode != .groups
        groupsQuery.isHidden = mode != .groups
        sizeLegend.isHidden = mode != .groups
        threeDPanel.isHidden = mode != .threeD
        forces3DPanel.isHidden = mode != .threeD
        historyPanel.isHidden = mode != .history
        timelineBar.isHidden = mode != .history
        zoomColumn.isHidden = true  // the window's bottom bar has the zoom
        statsLabel.isHidden = mode == .history
        updateEmptyState()
        if mode == .history { syncTimelineChrome() }
    }

    func updateEmptyState() {
        if topology.ids.isEmpty && model.nodes.isEmpty {
            emptyLabel.stringValue = "Open or generate a map to explore its graph"
            emptyLabel.isHidden = false
        } else if mode == .local && model.selectedID == nil {
            emptyLabel.stringValue = "Select a node to explore its local graph"
            emptyLabel.isHidden = false
        } else if mode == .history && timeline == nil {
            emptyLabel.stringValue = "This map has no history yet"
            emptyLabel.isHidden = false
        } else {
            emptyLabel.isHidden = true
        }
    }

    /// In the local graph the selected node stays still and its neighborhood settles around it.
    func updateLocalPin() {
        if let pinnedLocalIndex, pinnedLocalIndex < simulation.count { simulation.unpin(pinnedLocalIndex) }
        pinnedLocalIndex = nil
        guard mode == .local, let id = model.selectedID, let index = topology.indexByID[id], index < simulation.count else { return }
        // Seed the neighborhood on rings by distance around the selection, so it grows evenly in every direction.
        var neighbors = [[Int]](repeating: [], count: simulation.count)
        for link in topology.links where link.source < simulation.count && link.target < simulation.count {
            neighbors[link.source].append(link.target)
            neighbors[link.target].append(link.source)
        }
        var distance = [Int](repeating: -1, count: simulation.count)
        distance[index] = 0
        var rings: [[Int]] = [[index]]
        var queue = [index]
        var cursor = 0
        while cursor < queue.count {
            let current = queue[cursor]
            cursor += 1
            for next in neighbors[current] where distance[next] < 0 {
                distance[next] = distance[current] + 1
                if rings.count <= distance[next] { rings.append([]) }
                rings[distance[next]].append(next)
                queue.append(next)
            }
        }
        let step = 70 + model.settings.linkDistance * 120
        for (depth, ring) in rings.enumerated() where depth > 0 {
            for (slot, node) in ring.enumerated() {
                let angle = Double(slot) / Double(ring.count) * 2 * .pi + Double(depth) * 0.6
                simulation.place(node, at: CGPoint(x: cos(angle) * step * Double(depth), y: sin(angle) * step * Double(depth)))
            }
        }
        for node in 0..<simulation.count where distance[node] < 0 {
            simulation.place(node, at: CGPoint(x: step * Double(rings.count) * cos(Double(node)), y: step * Double(rings.count) * sin(Double(node))))
        }
        simulation.pin(index, at: .zero)
        pinnedLocalIndex = index
    }

    // MARK: Screen geometry

    func screenGeometry() -> ForceGraphScreen {
        let count = min(simulation.count, radii.count, topology.ids.count)
        var visible = [Bool](repeating: true, count: count)
        if mode == .history, let timeline {
            for index in 0..<count where (timeline.keys[topology.ids[index]] ?? timeline.range.lowerBound) > timelineTime {
                visible[index] = false
            }
        }
        if mode == .local && model.selectedID == nil { visible = [Bool](repeating: false, count: count) }
        guard mode == .threeD else {
            // Plain loops over local copies: closures here would check the main actor on every call.
            let zoom = zoom, offset = offset
            let xs = simulation.xs, ys = simulation.ys, radii = radii
            var points = [NSPoint](repeating: .zero, count: count)
            var sizes = [CGFloat](repeating: 0, count: count)
            for index in 0..<count {
                points[index] = NSPoint(x: xs[index] * zoom + offset.x, y: ys[index] * zoom + offset.y)
                sizes[index] = max(1.6, CGFloat(radii[index]) * zoom)
            }
            return ForceGraphScreen(points: points, sizes: sizes, visible: visible)
        }
        let (center, extent) = graphCenterAndExtent()
        if depthCache.count != count || depthCacheSpread != spread3D {
            depthCache = ForceGraph3D.depths(topology: topology, extent: extent, spread: spread3D)
            depthCacheSpread = spread3D
        }
        var screen = ForceGraphScreen(points: [], sizes: [], visible: visible)
        screen.points.reserveCapacity(count)
        for index in 0..<count {
            let position = simulation.position(index)
            let projection = camera.project(x: position.x - center.x, y: position.y - center.y,
                                            z: depthCache.indices.contains(index) ? depthCache[index] : 0, extent: extent)
            screen.points.append(NSPoint(x: bounds.midX + pan3D.x + projection.x * zoom, y: bounds.midY + pan3D.y + projection.y * zoom))
            let depthBoost = pow(projection.scale, 0.5 + depthScale3D * 2)
            screen.sizes.append(max(1.2, CGFloat(radii[index]) * zoom * depthBoost))
            screen.depths.append(projection.depth)
            screen.scales.append(projection.scale)
        }
        return screen
    }

    func graphCenterAndExtent() -> (CGPoint, Double) {
        let count = simulation.count
        guard count > 0 else { return (.zero, 100) }
        var sx = 0.0, sy = 0.0
        for index in 0..<count {
            sx += simulation.xs[index]
            sy += simulation.ys[index]
        }
        let center = CGPoint(x: sx / Double(count), y: sy / Double(count))
        var extent = 50.0
        for index in 0..<count {
            extent = max(extent, abs(simulation.xs[index] - center.x), abs(simulation.ys[index] - center.y))
        }
        return (center, extent)
    }

    func fit3D() {
        guard bounds.width > 50, simulation.count > 0 else { return }
        let (_, extent) = graphCenterAndExtent()
        zoom = max(0.05, min(3, min(bounds.width, bounds.height) / (extent * 2.3)))
        needsDisplay = true
    }

    // MARK: Mode buckets

    /// Color bucket per node for this frame (`-1` hides the node) and the palette the buckets index.
    func frameBuckets(screen: ForceGraphScreen) -> (of: [Int], colors: [NSColor], distances: [Int]) {
        let count = screen.points.count
        switch mode {
        case .local:
            var distances = [Int](repeating: Int.max, count: count)
            if let id = model.selectedID, let start = topology.indexByID[id], start < count {
                var neighbors = [[Int]](repeating: [], count: count)
                for link in topology.links where link.source < count && link.target < count {
                    neighbors[link.source].append(link.target)
                    neighbors[link.target].append(link.source)
                }
                distances[start] = 0
                var queue = [start]
                var cursor = 0
                while cursor < queue.count {
                    let current = queue[cursor]
                    cursor += 1
                    for next in neighbors[current] where distances[next] == Int.max {
                        distances[next] = distances[current] + 1
                        queue.append(next)
                    }
                }
            }
            let colors = [StudioTheme.vivid(0x22D3EE), StudioTheme.vivid(0x7DB9DE), StudioTheme.vivid(0x7C8799), StudioTheme.vivid(0x4B5563)]
            let of = (0..<count).map { screen.visible[$0] ? min(distances[$0], 3) : -1 }
            return (of, colors, distances)
        case .history:
            let window = max((timeline?.span ?? 1) * 0.08, 1e-6)
            let colors = [StudioTheme.vivid(0x4ADE80), StudioTheme.vivid(0x8C96A8)]
            let of = (0..<count).map { index -> Int in
                guard screen.visible[index] else { return -1 }
                let key = timeline?.keys[topology.ids[index]] ?? 0
                return key > timelineTime - window ? 0 : 1
            }
            return (of, colors, [])
        default:
            var of = [Int](repeating: -1, count: count)
            let bucketOf = bucketOf
            for index in 0..<count where screen.visible[index] { of[index] = bucketOf[index] }
            return (of, bucketColors, [])
        }
    }

    // MARK: Groups

    /// The blob of every group of three nodes or more: a translucent fill (rasterized in software, in parallel, as
    /// Core Graphics filled these large shapes slowly at 2×), an outline and the group's name. The geometry is computed
    /// again only when a node moved or the zoom changed.
    func drawGroupBlobs(_ context: CGContext, screen: ForceGraphScreen, scale: CGFloat) {
        var maximumGroup = -1
        for index in screen.points.indices where screen.visible[index] { maximumGroup = max(maximumGroup, topology.groupIndex[index]) }
        guard maximumGroup >= 0 else { return }
        var pointsByGroup = [[CGPoint]](repeating: [], count: maximumGroup + 1)
        for index in screen.points.indices where screen.visible[index] {
            pointsByGroup[topology.groupIndex[index]].append(screen.points[index])
        }
        let padding = 14 + 10 * min(1.5, zoom)
        let blobs: [GroupBlob]
        if let cached = groupBlobCache, cached.padding == padding, cached.pointsByGroup == pointsByGroup {
            blobs = cached.blobs
        } else {
            blobs = GroupBlobCache.blobs(pointsByGroup: pointsByGroup, padding: padding)
            groupBlobCache = GroupBlobCache(pointsByGroup: pointsByGroup, padding: padding, blobs: blobs)
        }
        var fills = SoftwareRaster(bounds: bounds, scale: scale, colorSpace: SoftwareRaster.drawingSpace(of: context))
        for blob in blobs {
            let color = StudioTheme.groupPalette[blob.group % StudioTheme.groupPalette.count]
            fills.addFill(blob.polygon, color: color.withAlphaComponent(0.09))
        }
        fills.draw(in: context, cache: blobRasterCache)
        var names: [Int: String] = [:]
        for group in model.groups { names[group.colorIndex] = group.name }
        for blob in blobs {
            let color = StudioTheme.groupPalette[blob.group % StudioTheme.groupPalette.count]
            context.addPath(blob.path)
            context.setStrokeColor(color.withAlphaComponent(0.42).cgColor)
            context.setLineWidth(1.3)
            context.strokePath()
            if let name = names[blob.group] {
                let box = blob.boundingBox
                let attributes: [NSAttributedString.Key: Any] = [.font: StudioTheme.font(12, .semibold),
                                                                 .foregroundColor: color.withAlphaComponent(0.95)]
                let text = name as NSString
                let size = text.size(withAttributes: attributes)
                text.draw(at: NSPoint(x: box.midX - size.width / 2, y: box.minY - size.height - 4), withAttributes: attributes)
            }
        }
    }

    // MARK: 3D

    func draw3D(_ context: CGContext, screen: ForceGraphScreen) {
        let (_, extent) = graphCenterAndExtent()
        let count = screen.points.count
        // Floor grid.
        let floorY = extent * 0.95
        let grid = CGMutablePath()
        let steps = 8
        for step in 0...steps {
            let t = -extent + Double(step) * extent * 2 / Double(steps)
            for (a, b) in [((t, -extent), (t, extent)), ((-extent, t), (extent, t))] {
                let p = camera.project(x: a.0, y: floorY, z: a.1, extent: extent)
                let q = camera.project(x: b.0, y: floorY, z: b.1, extent: extent)
                grid.move(to: NSPoint(x: bounds.midX + pan3D.x + p.x * zoom, y: bounds.midY + pan3D.y + p.y * zoom))
                grid.addLine(to: NSPoint(x: bounds.midX + pan3D.x + q.x * zoom, y: bounds.midY + pan3D.y + q.y * zoom))
            }
        }
        context.addPath(grid)
        context.setStrokeColor(StudioTheme.ink.withAlphaComponent(0.06).cgColor)
        context.setLineWidth(1)
        context.strokePath()

        let focusIndices: Set<Int>? = model.focus.map { Set($0.compactMap { topology.indexByID[$0] }) }
        // Links, per color bucket of their source, in one software-rasterized image.
        var bucketPaths = [[CGPoint]](repeating: [], count: bucketColors.count)
        for link in topology.links where link.source < count && link.target < count {
            bucketPaths[bucketOf[link.source]].append(screen.points[link.source])
            bucketPaths[bucketOf[link.source]].append(screen.points[link.target])
        }
        let scale = max(1, abs(context.userSpaceToDeviceSpaceTransform.a))
        let space = SoftwareRaster.drawingSpace(of: context)
        var raster = SoftwareRaster(bounds: bounds, scale: scale, colorSpace: space)
        for (bucket, segments) in bucketPaths.enumerated() where !segments.isEmpty {
            let style = raster.addStyle(color: StudioTheme.blend(bucketColors[bucket], with: StudioTheme.neutralNode, 0.4)
                .withAlphaComponent(focusIndices == nil ? 0.16 : 0.05), width: max(0.4, 0.3 + model.settings.lineThickness * 1.6))
            for start in stride(from: 0, to: segments.count - 1, by: 2) { raster.add(segments[start], segments[start + 1], style: style) }
        }
        // Nodes, far to near, as cached sprites (halo and fogged core), over the links in the same image.
        var order = (0..<count).map { (depth: screen.depths[$0], index: $0) }
        order.sort { $0.depth > $1.depth }
        let colorKeys = bucketColors.map(NodeSpriteCache.colorKey)
        for (_, index) in order {
            let point = screen.points[index]
            let radius = screen.sizes[index]
            guard bounds.insetBy(dx: -radius * 3, dy: -radius * 3).contains(point) else { continue }
            let fog = depthField ? max(0.18, min(1, 1 - (screen.depths[index] / extent + 1) / 2 * 0.85)) : 1
            let dimmed = focusIndices.map { !$0.contains(index) } ?? false
            let bucket = bucketOf[index]
            guard let sprite = sprites.sprite3D(radius: radius, color: bucketColors[bucket], colorKey: colorKeys[bucket],
                                                alpha: CGFloat(fog) * (dimmed ? 0.25 : 1), scale: raster.scale) else { continue }
            raster.addSprite(sprite, centeredAt: point)
        }
        raster.draw(in: context, cache: rasterCaches[0])
        if let id = model.selectedID, let index = topology.indexByID[id], index < count {
            ring(context, at: screen.points[index], radius: screen.sizes[index] + 4, color: .white, width: 2)
        }
        drawAxisGizmo(context)
    }

    func drawAxisGizmo(_ context: CGContext) {
        let origin = NSPoint(x: bounds.minX + 46, y: bounds.maxY - StudioBottomBar.clearance)
        let axes: [(String, (Double, Double, Double), NSColor)] = [
            ("X", (1, 0, 0), StudioTheme.vivid(0xF87171)), ("Y", (0, -1, 0), StudioTheme.vivid(0x4ADE80)),
            ("Z", (0, 0, 1), StudioTheme.vivid(0x60A5FA)),
        ]
        for (name, axis, color) in axes {
            let p = camera.project(x: axis.0 * 24, y: axis.1 * 24, z: axis.2 * 24, extent: 10_000)
            let end = NSPoint(x: origin.x + p.x, y: origin.y + p.y)
            context.move(to: origin)
            context.addLine(to: end)
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(1.6)
            context.strokePath()
            (name as NSString).draw(at: NSPoint(x: end.x + 2, y: end.y - 7),
                                    withAttributes: [.font: StudioTheme.font(10, .bold), .foregroundColor: color])
        }
    }

    // MARK: Chrome per mode

    func buildModeChrome() {
        // Local.
        let local = localPanel.addSection("Neighborhood")
        localDepthLabel.font = StudioTheme.mono(11.5, .medium)
        localDepthLabel.textColor = StudioTheme.textSecondary
        localDepthSlider.minValue = 1
        localDepthSlider.maxValue = 5
        localDepthSlider.numberOfTickMarks = 5
        localDepthSlider.allowsTickMarkValuesOnly = true
        localDepthSlider.integerValue = 2
        localDepthSlider.controlSize = .small
        localDepthSlider.target = self
        localDepthSlider.action = #selector(localDepthChanged(_:))
        localDepthSlider.setAccessibilityLabel("Local graph depth")
        local.addArrangedSubview(localDepthLabel)
        local.addArrangedSubview(localDepthSlider)
        localDepthSlider.widthAnchor.constraint(equalTo: local.widthAnchor).isActive = true
        let neighborLinks = NSButton(checkboxWithTitle: "Neighbor links", target: self, action: #selector(neighborLinksToggled(_:)))
        neighborLinks.controlSize = .small
        neighborLinks.state = .on
        local.addArrangedSubview(neighborLinks)

        // Groups.
        let groupsSection = groupsPanel.addSection("Groups & color rules")
        groupRulesStack.orientation = .vertical
        groupRulesStack.alignment = .leading
        groupRulesStack.spacing = 2
        groupsSection.addArrangedSubview(groupRulesStack)
        groupRulesStack.widthAnchor.constraint(equalTo: groupsSection.widthAnchor).isActive = true
        groupsQuery.placeholderString = "Filter: module:Graph kind:function path:Update"
        groupsQuery.font = StudioTheme.font(12)
        groupsQuery.target = self
        groupsQuery.action = #selector(queryChanged(_:))
        groupsQuery.sendsSearchStringImmediately = true
        let sizes = sizeLegend.addSection("Node size")
        for (text, radius) in [("1 – 3 links", 3.0), ("4 – 15 links", 5.5), ("16+ links", 8.0)] {
            let dot = NSView()
            dot.wantsLayer = true
            dot.layer?.cornerRadius = radius
            dot.layer?.backgroundColor = StudioTheme.textSecondary.themed
            dot.translatesAutoresizingMaskIntoConstraints = false
            let holder = NSView()
            holder.translatesAutoresizingMaskIntoConstraints = false
            holder.addSubview(dot)
            NSLayoutConstraint.activate([
                holder.widthAnchor.constraint(equalToConstant: 18), holder.heightAnchor.constraint(equalToConstant: 18),
                dot.widthAnchor.constraint(equalToConstant: radius * 2), dot.heightAnchor.constraint(equalToConstant: radius * 2),
                dot.centerXAnchor.constraint(equalTo: holder.centerXAnchor), dot.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
            ])
            let row = NSStackView(views: [holder, StudioTheme.label(text, size: 11.5, color: StudioTheme.textSecondary)])
            row.orientation = .horizontal
            row.spacing = 8
            sizes.addArrangedSubview(row)
        }

        // 3D.
        let view3D = threeDPanel.addSection("Camera")
        for (title, state, action) in [("Auto rotate", autoRotate, #selector(autoRotateToggled(_:))),
                                       ("Depth field", depthField, #selector(depthFieldToggled(_:)))] {
            let box = NSButton(checkboxWithTitle: title, target: self, action: action)
            box.controlSize = .small
            box.state = state ? .on : .off
            view3D.addArrangedSubview(box)
        }
        view3D.addArrangedSubview(ForceGraphPill(title: "Reset camera", symbol: "camera.metering.center.weighted",
                                                 target: self, action: #selector(resetCameraTapped)))
        view3D.addArrangedSubview(StudioTheme.label("Drag to orbit · ⇧ drag to pan", size: 10.5, color: StudioTheme.textTertiary))
        let forces = forces3DPanel.addSection("3D forces")
        for (title, value, tag) in [("Spread", spread3D, 0), ("Camera speed", cameraSpeed, 1), ("Node depth scale", depthScale3D, 2)] {
            let label = StudioTheme.label(title, size: 11.5, color: StudioTheme.textSecondary)
            let slider = NSSlider(value: value, minValue: 0, maxValue: 1, target: self, action: #selector(slider3DChanged(_:)))
            slider.controlSize = .small
            slider.tag = tag
            slider.setAccessibilityLabel(title)
            forces.addArrangedSubview(label)
            forces.addArrangedSubview(slider)
            forces.setCustomSpacing(2, after: label)
            slider.widthAnchor.constraint(equalTo: forces.widthAnchor).isActive = true
        }

        // History.
        historyBuckets.orientation = .vertical
        historyBuckets.alignment = .leading
        historyBuckets.spacing = 2
        let revisions = historyPanel.addSection("Revision history")
        revisions.addArrangedSubview(historyBuckets)
        historyBuckets.widthAnchor.constraint(equalTo: revisions.widthAnchor).isActive = true
        let stats = historyPanel.addSection("At this point")
        historyStats.font = StudioTheme.mono(11)
        historyStats.textColor = StudioTheme.textSecondary
        stats.addArrangedSubview(historyStats)
        timelineBar.onScrub = { [weak self] fraction in self?.scrubTimeline(to: fraction) }
        timelineBar.onPlay = { [weak self] in self?.togglePlayback() }
        timelineBar.onStep = { [weak self] direction in self?.stepTimeline(direction) }

        for view in [localPanel, groupsPanel, groupsQuery, sizeLegend, threeDPanel, forces3DPanel, historyPanel, timelineBar] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        StudioTheme.styleControl(groupsQuery, radius: 8)
        // Soft constraints only: the filter field must never make the graph wider than its panel.
        let queryFits = groupsQuery.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14)
        queryFits.priority = .defaultHigh
        let queryMinimum = groupsQuery.widthAnchor.constraint(greaterThanOrEqualToConstant: 140)
        queryMinimum.priority = NSLayoutConstraint.Priority(740)
        let preferredQueryWidth = groupsQuery.widthAnchor.constraint(equalToConstant: 360)
        preferredQueryWidth.priority = .defaultLow
        NSLayoutConstraint.activate([queryFits, queryMinimum, preferredQueryWidth])
        NSLayoutConstraint.activate([
            localPanel.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            localPanel.centerXAnchor.constraint(equalTo: centerXAnchor),
            localPanel.widthAnchor.constraint(equalToConstant: 220),
            groupsPanel.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            groupsPanel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            groupsPanel.widthAnchor.constraint(equalToConstant: 206),
            groupsPanel.bottomAnchor.constraint(lessThanOrEqualTo: zoomColumn.topAnchor, constant: -12),
            groupsQuery.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            groupsQuery.leadingAnchor.constraint(equalTo: groupsPanel.trailingAnchor, constant: 14),
            groupsQuery.widthAnchor.constraint(lessThanOrEqualToConstant: 380),
            groupsQuery.heightAnchor.constraint(equalToConstant: 30),
            sizeLegend.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -StudioBottomBar.clearance),
            sizeLegend.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            sizeLegend.widthAnchor.constraint(equalToConstant: 150),
            threeDPanel.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            threeDPanel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            threeDPanel.widthAnchor.constraint(equalToConstant: 196),
            forces3DPanel.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            forces3DPanel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            forces3DPanel.widthAnchor.constraint(equalToConstant: 200),
            historyPanel.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            historyPanel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            historyPanel.widthAnchor.constraint(equalToConstant: 206),
            historyPanel.bottomAnchor.constraint(lessThanOrEqualTo: timelineBar.topAnchor, constant: -12),
            timelineBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            timelineBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            timelineBar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -StudioBottomBar.clearance),
            timelineBar.heightAnchor.constraint(equalToConstant: 96),
        ])
        applyModeChrome()
    }

    func rebuildGroupRules() {
        for view in groupRulesStack.arrangedSubviews {
            groupRulesStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let hidden = model.hiddenGroups
        for group in model.groups {
            let row = ForceGraphGroupRow(name: group.name, count: group.count,
                                         color: StudioTheme.groupPalette[group.colorIndex % StudioTheme.groupPalette.count],
                                         enabled: !hidden.contains(group.name), target: self, action: #selector(groupRuleToggled(_:)))
            groupRulesStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: groupRulesStack.widthAnchor).isActive = true
        }
    }

    func rebuildHistoryChrome() {
        for view in historyBuckets.arrangedSubviews {
            historyBuckets.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        guard let timeline else {
            timelineBar.configure(bars: [], title: "No history")
            return
        }
        let buckets = timeline.buckets()
        for (index, bucket) in buckets.enumerated().reversed().filter({ $0.element.added > 0 }).prefix(10) {
            let row = InspectorLinkButton(title: bucket.label, caption: "+\(bucket.added)",
                                          color: index == buckets.count - 1 ? StudioTheme.vivid(0x4ADE80) : StudioTheme.textTertiary,
                                          target: self, action: #selector(historyBucketTapped(_:)))
            row.tag = index
            historyBuckets.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: historyBuckets.widthAnchor).isActive = true
        }
        let first = timeline.label(for: timeline.range.lowerBound), last = timeline.label(for: timeline.range.upperBound)
        timelineBar.configure(bars: buckets.map(\.added), title: "Timeline: \(first) – \(last)")
        syncTimelineChrome()
    }

    func syncTimelineChrome() {
        guard let timeline else { return }
        let fraction = (timelineTime - timeline.range.lowerBound) / timeline.span
        timelineBar.update(fraction: fraction, label: timeline.label(for: timelineTime), playing: isPlayingTimeline)
        let visible = timeline.keys.values.filter { $0 <= timelineTime }.count
        let window = timeline.span * 0.08
        let recent = timeline.keys.values.filter { $0 <= timelineTime && $0 > timelineTime - window }.count
        historyStats.stringValue = "\(visible) of \(timeline.keys.count) nodes\n\(recent) recently added"
    }

    func scrubTimeline(to fraction: Double) {
        guard let timeline else { return }
        timelineTime = timeline.range.lowerBound + timeline.span * min(1, max(0, fraction))
        syncTimelineChrome()
        needsDisplay = true
    }

    func togglePlayback() {
        guard let timeline else { return }
        if !isPlayingTimeline && timelineTime >= timeline.range.upperBound { timelineTime = timeline.range.lowerBound }
        isPlayingTimeline.toggle()
        syncTimelineChrome()
        updateAnimation()
    }

    func stepTimeline(_ direction: Int) {
        guard let timeline else { return }
        let ends = timeline.buckets().map(\.end)
        if direction > 0 {
            timelineTime = ends.first { $0 > timelineTime + 1e-9 } ?? timeline.range.upperBound
        } else {
            timelineTime = ends.last { $0 < timelineTime - 1e-9 } ?? timeline.range.lowerBound
        }
        syncTimelineChrome()
        needsDisplay = true
    }

    /// Advances the continuous animations (3D auto-rotation, timeline playback); returns whether any is running.
    func advanceContinuousAnimations() -> Bool {
        var running = false
        if mode == .threeD && autoRotate {
            camera.yaw += 0.0015 + cameraSpeed * 0.012
            running = true
        }
        if mode == .history && isPlayingTimeline, let timeline {
            timelineTime += timeline.span / (60 * 9)
            if timelineTime >= timeline.range.upperBound {
                timelineTime = timeline.range.upperBound
                isPlayingTimeline = false
            }
            syncTimelineChrome()
            running = true
        }
        return running
    }

    var needsContinuousFrames: Bool {
        (mode == .threeD && autoRotate) || (mode == .history && isPlayingTimeline)
    }

    // MARK: Actions

    @objc func localDepthChanged(_ sender: NSSlider) {
        localDepthLabel.stringValue = "Depth \(sender.integerValue)"
        onDepthChanged?(sender.integerValue)
    }

    @objc func neighborLinksToggled(_ sender: NSButton) {
        showsNeighborLinks = sender.state == .on
        needsDisplay = true
    }

    @objc func queryChanged(_ sender: NSSearchField) {
        var filters = model.filters
        filters.query = sender.stringValue
        model.filters = filters
        syncTopology(previous: currentPositions())
    }

    @objc func groupRuleToggled(_ sender: ForceGraphGroupRow) {
        setGroup(sender.name, hidden: !model.hiddenGroups.contains(sender.name))
    }

    @objc func autoRotateToggled(_ sender: NSButton) {
        autoRotate = sender.state == .on
        updateAnimation()
    }

    @objc func depthFieldToggled(_ sender: NSButton) {
        depthField = sender.state == .on
        needsDisplay = true
    }

    @objc func resetCameraTapped() {
        camera = ForceGraphCamera()
        pan3D = .zero
        fit3D()
    }

    @objc func slider3DChanged(_ sender: NSSlider) {
        switch sender.tag {
        case 0: spread3D = sender.doubleValue
        case 1: cameraSpeed = sender.doubleValue
        default: depthScale3D = sender.doubleValue
        }
        needsDisplay = true
    }

    @objc func historyBucketTapped(_ sender: NSButton) {
        guard let timeline else { return }
        let buckets = timeline.buckets()
        guard buckets.indices.contains(sender.tag) else { return }
        isPlayingTimeline = false
        timelineTime = buckets[sender.tag].end
        syncTimelineChrome()
        needsDisplay = true
    }
}

/// The bottom timeline of the history mode: a histogram of added nodes, a scrubber and playback buttons.
@MainActor
final class ForceGraphTimelineBar: NSView {
    var onScrub: ((Double) -> Void)?
    var onPlay: (() -> Void)?
    var onStep: ((Int) -> Void)?
    private var bars: [Int] = []
    private var fraction = 1.0
    private let titleLabel = StudioTheme.label("Timeline", size: 12, weight: .semibold)
    private let currentLabel = StudioTheme.label("", size: 11.5, color: StudioTheme.textSecondary)
    private let slider = NSSlider(value: 1, minValue: 0, maxValue: 1, target: nil, action: nil)
    private var playButton: ForceGraphIconButton!

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        StudioTheme.stylePanel(self, radius: 12)
        playButton = ForceGraphIconButton(symbol: "play.fill", label: "Play timeline", target: self, action: #selector(playTapped))
        let back = ForceGraphIconButton(symbol: "backward.end.fill", label: "Previous step", target: self, action: #selector(backTapped))
        let forward = ForceGraphIconButton(symbol: "forward.end.fill", label: "Next step", target: self, action: #selector(forwardTapped))
        slider.target = self
        slider.action = #selector(scrubbed(_:))
        slider.isContinuous = true
        slider.controlSize = .small
        slider.setAccessibilityLabel("Timeline position")
        currentLabel.font = StudioTheme.mono(11, .medium)
        let controls = NSStackView(views: [back, playButton, forward])
        controls.orientation = .horizontal
        controls.spacing = 2
        for view in [titleLabel, currentLabel, slider, controls] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            currentLabel.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            currentLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            slider.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            slider.trailingAnchor.constraint(equalTo: controls.leadingAnchor, constant: -14),
            slider.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            controls.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            controls.centerYAnchor.constraint(equalTo: slider.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    func configure(bars: [Int], title: String) {
        self.bars = bars
        titleLabel.stringValue = title
        needsDisplay = true
    }

    func update(fraction: Double, label: String, playing: Bool) {
        self.fraction = fraction
        slider.doubleValue = fraction
        currentLabel.stringValue = label
        playButton.image = NSImage(systemSymbolName: playing ? "pause.fill" : "play.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !bars.isEmpty, let maximum = bars.max(), maximum > 0 else { return }
        let area = NSRect(x: 16, y: 34, width: bounds.width - 32 - 100, height: 26)
        let width = area.width / CGFloat(bars.count)
        for (index, value) in bars.enumerated() {
            let height = max(2, area.height * CGFloat(value) / CGFloat(maximum))
            let rect = NSRect(x: area.minX + CGFloat(index) * width + 1, y: area.maxY - height, width: max(1, width - 2), height: height)
            let reached = (Double(index) + 0.5) / Double(bars.count) <= fraction
            (reached ? StudioTheme.vivid(0x4ADE80, alpha: 0.75) : StudioTheme.textTertiary.withAlphaComponent(0.35)).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }

    @objc private func scrubbed(_ sender: NSSlider) { onScrub?(sender.doubleValue) }
    @objc private func playTapped() { onPlay?() }
    @objc private func backTapped() { onStep?(-1) }
    @objc private func forwardTapped() { onStep?(1) }
}
