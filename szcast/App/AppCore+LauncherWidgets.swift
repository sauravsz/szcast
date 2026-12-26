import AppKit

extension AppCore {
    func configureWidgetManager() {
        extensionWidgetManager.onOpenPreferences = { [weak self] _, widgetID in
            self?.settingsCoordinator.showManageWidgets(configuring: widgetID)
        }
        extensionWidgetManager.onDeepLink = { [weak self] link in
            self?.extensionCoordinator.runDeepLink(link)
        }
        extensionWidgetManager.onShowHUD = { [weak self] message in
            self?.showMessage(message)
        }
        extensionWidgetManager.onConfirmAlert = { [weak self] alert in
            await self?.extensionCoordinator.confirmExtensionAlert(alert) ?? false
        }
        extensionWidgetManager.onOpenWith = { [weak self] fileName, appNames in
            await self?.extensionCoordinator.chooseOpenWithOption(
                fileName: fileName, appNames: appNames)
        }
        extensionWidgetManager.onClosePalette = { [weak self] clearRootSearch in
            if clearRootSearch { self?.palette.query = "" }
            self?.paletteCoordinator.hidePalette(restoreFocus: false)
        }
        extensionWidgetManager.onReopenPalette = { [weak self] in
            self?.paletteCoordinator.showPalette(mode: .launcher)
        }
        extensionWidgetManager.onPasteTarget = { [weak self] in
            self?.paletteCoordinator.targetApp
        }
        extensionWidgetManager.onApplicationURLs = { [weak self] in
            self?.extensionCoordinator.applicationURLs ?? []
        }
        extensionWidgetManager.onRunCommand = { [weak self] owner, command, arguments, fallbackText, launchType, launchContext in
            guard let self else { return }
            let entry = self.extensions.entry(for: command, in: owner)
            self.extensionCoordinator.runExtensionCommand(
                entry, arguments: arguments, fallbackText: fallbackText,
                launchType: launchType, launchContext: launchContext)
        }
        extensionWidgetManager.reconcile(slots: rootWidgetStore.visibleSlots())
    }

    func onLauncherShownForWidgets() {
        let slots = rootWidgetStore.visibleSlots()
        updateLauncherPlayback(visible: slots.contains { $0.descriptor == .builtIn(.nowPlaying) })
        if let weatherSlot = slots.first(where: { $0.descriptor == .builtIn(.weather) }) {
            let cityPref = rootWidgetStore.preference("city", for: weatherSlot.id)
            let effective = cityPref.isEmpty ? settings.weatherDefaultCity : cityPref
            _ = WeatherService.shared.resolveWidgetWeather(defaultCity: effective)
        }
        if settings.flightTrackerEnabled,
            let flightSlot = slots.first(where: { $0.descriptor == .builtIn(.flightTracker) })
        {
            let code = rootWidgetStore.preference("flightCode", for: flightSlot.id)
            _ = FlightTrackerService.shared.resolveWidgetFlight(code: code)
        }
        extensionWidgetManager.onLauncherShown(slots: slots)
    }

    func onLauncherHiddenForWidgets() {
        updateLauncherPlayback(visible: false)
        extensionWidgetManager.onLauncherHidden()
    }
}
