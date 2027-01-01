import AppKit
import QuickLookUI
import SceneKit

final class PreviewViewController: NSViewController, QLPreviewingController {
    private let imageView = NSImageView()
    private let retryButton = NSButton(title: "Retry preview", target: nil, action: nil)
    private let modelButton = NSButton(title: "View 3D project", target: nil, action: nil)
    private let selectedModelButton = NSButton(title: "View selected plate in 3D", target: nil, action: nil)
    private let sceneView = SCNView()
    private let zoomControls = NSStackView()
    private var initialCameraTransform: SCNMatrix4?
    private var projectedSize = CGSize.zero
    private var lastFit: Double?
    private var fallbackFailure: String?
    private var imageDescription: String?
    private var fallbackWork: Task<Void, Never>?
    private var fallbackGeneration = UUID()
    private let toolpathButton = NSButton(title:"View toolpath",target:nil,action:nil)
    private let toolpathView = ToolpathView()
    private let layerSlider = NSSlider(value:0,minValue:0,maxValue:0,target:nil,action:nil)
    private let cumulativeButton = NSButton(checkboxWithTitle:"Show previous layers",target:nil,action:nil)
    private var toolpathPlates: [Int] = []
    private var toolpathWork: Task<Void,Never>?
    private var sourceURL: URL?
    private var modelWork: Task<Void, Never>?
    private let picker = NSPopUpButton()
    private let status = NSTextField(labelWithString: "")
    private var plates: [PlatePreview] = []
    private var printMetadata: [PrintPlateMetadata] = []
    private var plateIDs: [Int?] = []
    private var metadataUnavailable = false
    private var imagesUnavailable = false
    private var toolpathsUnavailable = false
    private let details = NSTextField(wrappingLabelWithString: "")
    private var generation = UUID()
    private var work: Task<Void, Never>?

    override func loadView() {
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.setAccessibilityLabel("Plate preview")
        sceneView.setAccessibilityLabel("Interactive 3D model")
        toolpathView.setAccessibilityElement(true)
        toolpathView.setAccessibilityRole(.image)
        toolpathView.setAccessibilityLabel("Layer toolpath preview")
        retryButton.target = self
        retryButton.action = #selector(retryInspection)
        retryButton.isHidden = true
        picker.target = self
        picker.action = #selector(selectPlate)
        status.alignment = .center
        status.lineBreakMode = .byWordWrapping
        modelButton.target = self
        modelButton.action = #selector(toggleModel)
        selectedModelButton.target = self
        selectedModelButton.action = #selector(toggleSelectedModel)
        selectedModelButton.isHidden = true
        sceneView.allowsCameraControl = true
        sceneView.autoenablesDefaultLighting = true
        sceneView.backgroundColor = .windowBackgroundColor
        sceneView.isHidden = true
        toolpathButton.target=self;toolpathButton.action=#selector(toggleToolpath)
        toolpathButton.isHidden=true
        toolpathView.isHidden=true
        layerSlider.target=self;layerSlider.action=#selector(changeLayer)
        layerSlider.isContinuous=false;layerSlider.isHidden=true
        cumulativeButton.target=self;cumulativeButton.action=#selector(changeLayer)
        cumulativeButton.isHidden=true
        details.alignment = .center
        details.maximumNumberOfLines = 6
        details.font = .systemFont(ofSize: 11)
        details.textColor = .secondaryLabelColor
        zoomControls.orientation = .horizontal
        zoomControls.spacing = 8
        for (title, action) in [("Zoom −", #selector(zoomOut)), ("Zoom +", #selector(zoomIn)), ("Fit / Reset", #selector(resetZoom))] {
            zoomControls.addArrangedSubview(NSButton(title: title, target: self, action: action))
        }
        zoomControls.isHidden = true
        let modeRow = NSStackView(views: [modelButton, selectedModelButton, toolpathButton, retryButton])
        modeRow.orientation = .horizontal
        modeRow.spacing = 4
        modeRow.distribution = .fillProportionally
        let stack = NSStackView(views: [imageView, sceneView, toolpathView, picker, modeRow, zoomControls, layerSlider, cumulativeButton, status, details])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        stack.distribution = .fill
        imageView.setContentHuggingPriority(.defaultLow, for: .vertical)
        sceneView.setContentHuggingPriority(.defaultLow, for: .vertical)
        toolpathView.setContentHuggingPriority(.defaultLow,for:.vertical)
        // Quick Look overlays its title bar on the top of the extension view.
        stack.edgeInsets = NSEdgeInsets(top: 56, left: 16, bottom: 16, right: 16)
        for canvas in [imageView as NSView, sceneView as NSView, toolpathView as NSView] {
            canvas.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        }
        for canvas in [imageView as NSView, sceneView as NSView, toolpathView as NSView] {
            let minimum = canvas.heightAnchor.constraint(greaterThanOrEqualToConstant: 80)
            minimum.priority = .defaultHigh; minimum.isActive = true
        }
        for control in [picker as NSView, modelButton as NSView, selectedModelButton as NSView, toolpathButton as NSView, retryButton as NSView, zoomControls as NSView, layerSlider as NSView, cumulativeButton as NSView] {
            control.setContentCompressionResistancePriority(.required, for: .vertical)
        }
        view = NSView(frame: NSRect(x: 0, y: 0, width: 620, height: 500))
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: view.topAnchor),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            imageView.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            sceneView.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            toolpathView.widthAnchor.constraint(equalTo:stack.widthAnchor,constant:-32),
            layerSlider.widthAnchor.constraint(equalTo:stack.widthAnchor,constant:-32),
            details.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            modeRow.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor, constant: -32)
            // Visible image/scene view is sized by the stack; avoid constraints on hidden arranged subviews.
        ])
        picker.isHidden = true
    }

    func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping (Error?) -> Void) {
        cancelFallback()
        fallbackFailure = nil; imageDescription = nil; lastFit = nil; projectedSize = .zero
        zoomControls.isHidden = true
        work?.cancel(); work = nil
        modelWork?.cancel(); modelWork = nil
        retryButton.isHidden = true
        toolpathWork?.cancel();toolpathWork=nil
        picker.isEnabled=true
        clearToolpath()
        toolpathPlates=[]
        toolpathButton.isHidden=true
        sourceURL = url
        sceneView.pointOfView = nil
        sceneView.scene = nil
        sceneView.isHidden = true
        imageView.isHidden = false
        modelButton.title = "View 3D project"
        modelButton.isHidden = false
        modelButton.isEnabled = false
        selectedModelButton.isHidden = true
        selectedModelButton.isEnabled = false
        let token = UUID()
        generation = token
        plates = []
        printMetadata = []
        plateIDs = []
        metadataUnavailable = false
        imagesUnavailable = false
        toolpathsUnavailable = false
        details.stringValue = ""
        picker.removeAllItems()
        picker.isHidden = true
        imageView.image = nil
        if url.pathExtension.lowercased() == "gcode" {
            modelButton.isHidden=true
            toolpathButton.isHidden=false
            toolpathButton.isEnabled=true
            status.stringValue="Loading toolpath…"
            handler(nil)
            toggleToolpath()
            return
        }
        if url.pathExtension.lowercased() == "stl" {
            modelButton.isEnabled = true
            status.stringValue = "Loading STL geometry…"
            handler(nil)
            toggleModel()
            return
        }
        status.stringValue = "Loading embedded plate images…"
        work = Task { @MainActor [weak self] in
            let reader = Task.detached(priority: .userInitiated) { try ProjectInspection.read(url) }
            do {
                let result = try await withTaskCancellationHandler(operation: {
                    try await reader.value
                }, onCancel: { reader.cancel() })
                guard let self, self.generation == token, !Task.isCancelled else {
                    handler(CancellationError()); return
                }
                self.work = nil
                self.plates = result.plates
                self.printMetadata = result.metadata
                self.metadataUnavailable = result.metadataUnavailable
                self.imagesUnavailable = result.imagesUnavailable
                self.toolpathsUnavailable = result.toolpathsUnavailable
                self.toolpathPlates = result.toolpathPlates
                let ids = Set(result.plates.compactMap(\.plate) + result.metadata.map(\.plate) + result.toolpathPlates).sorted()
                self.plateIDs = ids.map(Optional.some)
                if result.plates.contains(where: { $0.plate == nil }) { self.plateIDs.insert(nil, at: 0) }
                self.picker.addItems(withTitles: self.plateIDs.map { $0.map { "Plate \($0)" } ?? "Project preview" })
                self.picker.isHidden = self.plateIDs.count < 2
                if !self.plateIDs.isEmpty { self.picker.selectItem(at: 0) }
                self.selectPlate()
                self.modelButton.isEnabled = true
                handler(nil)
            } catch {
                if let self, self.generation == token, !Task.isCancelled {
                    self.work = nil
                    let reason = error as? PreviewError
                    self.status.stringValue = reason?.errorDescription ?? "Unable to preview this project."
                    self.modelButton.isEnabled = false
                    self.retryButton.isHidden = reason != .busy && reason != .deadline
                }
                handler(nil)
            }
        }
    }

    @objc private func retryInspection() {
        guard let url = sourceURL, work == nil, !retryButton.isHidden else { return }
        preparePreviewOfFile(at: url) { _ in }
    }

    private func cancelFallback() {
        fallbackGeneration = UUID()
        fallbackWork?.cancel()
        fallbackWork = nil
    }

    private func requestFallback() {
        guard let url = sourceURL, url.pathExtension.lowercased() == "3mf", !imagesUnavailable else { return }
        let plate = plateIDs.count > 1 ? selectedPlate : nil
        guard plateIDs.count <= 1 || plate != nil else { return }
        let token = fallbackGeneration
        status.stringValue = PreviewInteraction.status("Generating geometry preview…", toolpathsUnavailable: toolpathsUnavailable, failure: fallbackFailure)
        fallbackWork = Task { @MainActor [weak self] in
            let worker = Task.detached(priority: .userInitiated) {
                try ResourceBudget.withDeadline(seconds: 3) {
                    let model = try GeometryReader.readThumbnail(url, plate: plate)
                    return try MeshThumbnail.render(model, edge: 512)
                }
            }
            do {
                let image = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                guard let self, self.fallbackGeneration == token, !Task.isCancelled else { return }
                self.fallbackWork = nil
                self.imageView.image = NSImage(cgImage: image, size: .zero)
                let description = (plate.map { "Generated plate \($0) preview" } ?? "Generated whole-project preview") + " · Approximate colors · Not a print validation"
                self.imageDescription = description
                self.status.stringValue = PreviewInteraction.status(description, toolpathsUnavailable:self.toolpathsUnavailable,failure:self.fallbackFailure)
            } catch {
                guard let self, self.fallbackGeneration == token, !Task.isCancelled else { return }
                self.fallbackWork = nil
                self.status.stringValue = PreviewInteraction.status("No embedded preview. Select View 3D project to try geometry.", toolpathsUnavailable:self.toolpathsUnavailable,failure:self.fallbackFailure)
            }
        }
    }

    @objc private func zoomIn() { adjustZoom(1.25) }
    @objc private func zoomOut() { adjustZoom(0.8) }
    private func adjustZoom(_ factor: Double) {
        if !toolpathView.isHidden { toolpathView.adjustZoom(CGFloat(factor)); return }
        guard let camera = sceneView.pointOfView?.camera else { return }
        camera.orthographicScale = max(0.15, min(12, camera.orthographicScale / factor))
    }
    @objc private func resetZoom() {
        if !toolpathView.isHidden { toolpathView.resetZoom(); return }
        if let initialCameraTransform { sceneView.pointOfView?.transform = initialCameraTransform }
        sceneView.pointOfView?.camera?.orthographicScale = fittedCameraScale
        sceneView.defaultCameraController.target = SCNVector3Zero
    }

    private var fittedCameraScale: Double {
        let width = Double(sceneView.bounds.width), height = Double(sceneView.bounds.height)
        guard width > 0, height > 0 else { return 2.5 }
        return PreviewInteraction.rotationFit(radius:Double(projectedSize.width)/2,aspect:width/height)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        guard !sceneView.isHidden, let camera = sceneView.pointOfView?.camera else { return }
        let fit = fittedCameraScale
        if let lastFit, lastFit > 0, abs(lastFit-fit) > 0.001 { camera.orthographicScale = max(0.05, min(12, camera.orthographicScale * fit/lastFit)) }
        lastFit = fit
    }

    @objc private func toggleModel() { showModel(plate: nil) }
    @objc private func toggleSelectedModel() {
        guard let id = selectedPlate else { return }
        showModel(plate: id)
    }
    private func showModel(plate: Int?) {
        guard modelWork == nil, toolpathWork == nil else { return }
        cancelFallback()
        if !toolpathView.isHidden || toolpathWork != nil {
            toolpathWork?.cancel();toolpathWork=nil;clearToolpath()
        }
        if !sceneView.isHidden {
            sceneView.scene = nil
            sceneView.isHidden = true
            zoomControls.isHidden = true
            imageView.isHidden = false
            picker.isHidden = plateIDs.count < 2
            modelButton.title = "View 3D project"
            selectPlate()
            return
        }
        guard let url = sourceURL else { return }
        let token = generation
        modelButton.isEnabled = false
        selectedModelButton.isEnabled = false
        toolpathButton.isEnabled = false
        picker.isEnabled = false
        status.stringValue = plate.map { "Loading plate \($0) geometry…" } ?? "Loading project geometry…"
        modelWork = Task { @MainActor [weak self] in
            let reader = Task.detached(priority: .userInitiated) {
                try ResourceBudget.withDeadline(seconds: 8) {
                    let model = try GeometryReader.read(url, plate: plate)
                    let (scene, projected) = try ModelScene.make(model)
                    return (scene, model.dimensions, model.triangleCount, projected)
                }
            }
            do {
                let (scene, d, triangleCount, projected) = try await withTaskCancellationHandler(operation: { try await reader.value }, onCancel: { reader.cancel() })
                guard let self, self.generation == token, !Task.isCancelled else { return }
                self.modelWork = nil
                self.picker.isEnabled = true
                self.projectedSize = projected; self.lastFit = nil
                self.sceneView.scene = scene
                self.sceneView.pointOfView = scene.rootNode.childNodes.first { $0.camera != nil }
                self.initialCameraTransform = self.sceneView.pointOfView?.transform
                self.zoomControls.isHidden = false
                self.imageView.isHidden = true
                self.picker.isHidden = true
                self.toolpathButton.isHidden=true
                self.sceneView.isHidden = false
                self.view.layoutSubtreeIfNeeded()
                self.sceneView.pointOfView?.camera?.orthographicScale = self.fittedCameraScale
                self.lastFit = self.fittedCameraScale
                self.selectedModelButton.isHidden = true
                self.modelButton.title = "Back to plate preview"
                self.details.stringValue = ""
                if url.pathExtension.lowercased() == "stl" {
                    self.status.stringValue = String(format: "STL · %.1f × %.1f × %.1f (assumed mm) · %d triangles", d.x,d.y,d.z,triangleCount)
                    self.modelButton.isHidden = true
                } else {
                    let scope = plate.map { "Plate \($0)" } ?? "Whole project"
                    self.status.stringValue = String(format: "%@ · %.1f × %.1f × %.1f mm · %d triangles · Approximate colors", scope,d.x,d.y,d.z,triangleCount)
                }
                self.modelButton.isEnabled = true
            } catch {
                guard let self, self.generation == token, !Task.isCancelled else { return }
                self.modelWork = nil
                self.picker.isEnabled = true
                self.toolpathButton.isEnabled = !self.toolpathButton.isHidden
                self.modelButton.isEnabled = true
                self.selectedModelButton.isEnabled = !self.selectedModelButton.isHidden
                self.status.stringValue = (error as? PreviewError)?.errorDescription ?? (error as? GeometryError)?.errorDescription ?? "Unable to display 3D geometry."
                if plate != nil { self.status.stringValue += " · Try whole-project 3D." }
                self.fallbackFailure = self.status.stringValue
                if self.imageView.image == nil { self.requestFallback() }
                else { self.status.stringValue = PreviewInteraction.status(self.imageDescription ?? "Plate preview", toolpathsUnavailable:self.toolpathsUnavailable, failure:self.fallbackFailure) }
            }
        }
    }

    private func clearToolpath() {
        toolpathView.clear();toolpathView.isHidden=true
        zoomControls.isHidden=true
        layerSlider.isHidden=true;cumulativeButton.isHidden=true
        cumulativeButton.state = .off
        toolpathButton.title="View toolpath"
    }

    private var selectedPlate: Int? {
        let index=picker.indexOfSelectedItem
        return plateIDs.indices.contains(index) ? plateIDs[index]:nil
    }

    @objc private func toggleToolpath() {
        cancelFallback()
        guard let url=sourceURL else { return }
        if !toolpathView.isHidden {
            clearToolpath()
            imageView.isHidden=false
            picker.isHidden=plateIDs.count<2
            modelButton.isHidden=false
            selectPlate()
            return
        }
        let standalone=url.pathExtension.lowercased()=="gcode"
        let plate=selectedPlate
        guard standalone || plate.map({toolpathPlates.contains($0)})==true else { return }
        let token=generation
        toolpathButton.isEnabled=false;modelButton.isEnabled=false;selectedModelButton.isEnabled=false;picker.isEnabled=false
        status.stringValue="Loading deposition toolpath…"
        toolpathWork=Task { @MainActor [weak self] in
            let reader=Task.detached(priority:.userInitiated) { try GCodeReader.read(url,plate:plate) }
            do {
                let path=try await withTaskCancellationHandler(operation:{try await reader.value},onCancel:{reader.cancel()})
                guard let self,self.generation==token,!Task.isCancelled else { return }
                self.toolpathWork=nil
                self.sceneView.scene=nil;self.sceneView.isHidden=true
                self.imageView.isHidden=true;self.picker.isHidden=true
                let colors = self.printMetadata.first { $0.plate == plate }?.toolColors ?? [:]
                self.toolpathView.setToolpath(path, colors: colors);self.toolpathView.isHidden=false
                self.zoomControls.isHidden=false
                self.layerSlider.maxValue=Double(path.layers.count-1);self.layerSlider.doubleValue=0
                self.layerSlider.isHidden=path.layers.count<2
                self.cumulativeButton.isHidden=path.layers.count<2
                self.toolpathButton.title="Back to plate preview"
                self.toolpathButton.isHidden=standalone
                self.toolpathButton.isEnabled=true
                self.modelButton.isHidden=true;self.modelButton.isEnabled=true;self.selectedModelButton.isHidden=true
                self.picker.isEnabled=true
                self.changeLayer()
            } catch {
                guard let self,self.generation==token,!Task.isCancelled else { return }
                self.toolpathWork=nil
                self.status.stringValue=(error as? PreviewError)?.errorDescription ?? (error as? ToolpathError)?.errorDescription ?? "Unable to display toolpath."
                self.fallbackFailure = self.status.stringValue
                if self.imageView.image == nil && !standalone { self.requestFallback() }
                else if self.imageView.image != nil { self.status.stringValue = PreviewInteraction.status(self.imageDescription ?? "Plate preview", toolpathsUnavailable:self.toolpathsUnavailable, failure:self.fallbackFailure) }
                self.toolpathButton.isEnabled=true;self.modelButton.isEnabled=true;self.selectedModelButton.isEnabled = !self.selectedModelButton.isHidden;self.picker.isEnabled=true
            }
        }
    }

    @objc private func changeLayer() {
        guard let path=toolpathView.toolpath else { return }
        let index=max(0,min(path.layers.count-1,Int(layerSlider.doubleValue.rounded())))
        toolpathView.select(layer: index, cumulative: cumulativeButton.state == .on)
        let label=selectedPlate.map { "Plate \($0) · " } ?? ""
        status.stringValue=String(format:"%@Z height %.3f mm · %d / %d",label,path.layers[index].height,index+1,path.layers.count)
        let colorLabel = toolpathView.toolColors.isEmpty ? "Tool colors are illustrative" : "Embedded filament colors where available; others illustrative"
        details.stringValue="Approximate deposited paths · \(colorLabel) · \(path.segmentCount) segments"
        if path.omittedMoves>0 { details.stringValue += " · Some lines omitted (\(path.omittedMoves))" }
    }

    @objc private func selectPlate() {
        cancelFallback()
        fallbackFailure = nil; imageDescription = nil
        let index = max(0, picker.indexOfSelectedItem)
        let id = plateIDs.indices.contains(index) ? plateIDs[index] : nil
        selectedModelButton.isHidden = plateIDs.count < 2 || id == nil
        selectedModelButton.isEnabled = !selectedModelButton.isHidden
        toolpathButton.isHidden = id.map { !toolpathPlates.contains($0) } ?? true
        toolpathButton.isEnabled = !toolpathButton.isHidden
        let preview = plates.first { $0.plate == id }
        imageView.image = preview.map { NSImage(cgImage: $0.image, size: .zero) }
        status.stringValue = preview == nil ? (imagesUnavailable ? "Embedded images unavailable (invalid or over preview limits)." : "No embedded image for this plate.") : "Embedded slicer preview · Not a print validation"
        if preview != nil { imageDescription = status.stringValue }
        if toolpathsUnavailable { status.stringValue += " · Toolpaths unavailable (invalid archive metadata)." }
        if preview == nil { requestFallback() }
        guard let id, let estimate = printMetadata.first(where: { $0.plate == id }) else {
            details.stringValue = metadataUnavailable ? "Print estimates unavailable (invalid metadata)." : "No slicer estimates available for this plate."
            return
        }
        var values: [String] = []
        if let seconds = estimate.durationSeconds {
            values.append("Estimated time: \(PreviewInteraction.time(seconds))")
        }
        if let weight = estimate.weightGrams { values.append(String(format: "Estimated filament: %.2f g", weight)) }
        if let printer = estimate.printer { values.append("Printer ID: \(printer)") }
        var filament = estimate.filaments.prefix(4).map { item -> String in
            var parts = ["Slot \(item.id)", item.material ?? "", item.color ?? ""]
            if let grams = item.grams { parts.append(String(format: "%.2f g", grams)) }
            if let meters = item.meters { parts.append(String(format: "%.2f m", meters)) }
            return parts.filter { !$0.isEmpty }.joined(separator: " ")
        }
        if estimate.filaments.count > 4 { filament.append("+\(estimate.filaments.count - 4) more slots") }
        details.stringValue = ([values.joined(separator: " · "), filament.joined(separator: "\n")]).filter { !$0.isEmpty }.joined(separator: "\n")
        if details.stringValue.isEmpty { details.stringValue = "No numeric slicer estimates for this plate." }
    }
    override func viewDidDisappear() {
        super.viewDidDisappear()
        generation = UUID()
        cancelFallback()
        work?.cancel(); work = nil
        modelWork?.cancel(); modelWork = nil
        toolpathWork?.cancel();toolpathWork=nil;clearToolpath()
        sceneView.pointOfView = nil
        sceneView.scene = nil
        sourceURL = nil
        plates = []; printMetadata = []; plateIDs = []; toolpathPlates = []
        metadataUnavailable = false; imagesUnavailable = false; toolpathsUnavailable = false
        retryButton.isHidden = true
        picker.removeAllItems(); details.stringValue = ""; status.stringValue = ""
        imageView.image = nil
    }
}
