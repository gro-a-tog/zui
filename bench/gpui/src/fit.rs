//! A platform whose windows lay their scene out at the size it was designed
//! for and draw it shrunk or grown to fit the window, as each web page of the
//! benchmark scales its scene with a CSS transform and as zui's windows do
//! with the platform of `bench/zui/fit.zig`.
//!
//! `bench/scenes.md` lays every scene out in 1920 by 1080 logical pixels, and
//! the window of the isolated compositor is 1280 by 720. This platform tells
//! gpui that each window is as large as the design, and that each logical
//! pixel of it covers the window's scale times the ratio that fits the design
//! inside the window, two thirds there. gpui then lays the scene out at the
//! design's size and snaps its edges to device pixels, and the renderer of the
//! window draws a buffer of the window's own size. Positions in events go from
//! the window's pixels to the design's, and positions the app hands back go
//! the other way.
//!
//! Every other call goes to the platform or the window underneath unchanged,
//! including each provided method that gpui's Linux platform and its Wayland
//! window override, so that the trait's default never stands in for theirs.

use std::cell::Cell;
use std::ffi::OsString;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::sync::Arc;
use std::time::Instant;

use anyhow::Result;
use futures::channel::oneshot;
use gpui::{
    A11yCallbacks, Action, ActivityGuard, AnyWindowHandle, BackgroundExecutor, Bounds, Capslock,
    ClipboardItem, Corners, CursorStyle, Decorations, DispatchEventResult, ExternalDragPayload,
    FileDropEvent, ForegroundExecutor, GpuSpecs, GraphicalEnvironment, Keymap, LongPressEvent,
    Menu, MenuItem, Modifiers, MouseDownEvent, MouseExitEvent, MouseMoveEvent, MousePressureEvent,
    MouseUpEvent, OwnedMenu, PathPromptOptions, PinchEvent, Pixels, Platform, PlatformAtlas,
    PlatformDisplay, PlatformInfo, PlatformInput, PlatformInputHandler, PlatformKeyboardLayout,
    PlatformKeyboardMapper, PlatformTextSystem, PlatformWindow, Point, PowerMode, PromptButton,
    PromptLevel, RequestFrameOptions, ResizeEdge, Scene, ScrollDelta, ScrollEvent, Size,
    SystemNotification, SystemNotificationResponse, Task, ThermalState, TouchDragEvent, TouchEvent,
    WindowAppearance, WindowBackgroundAppearance, WindowBounds, WindowButtonLayout,
    WindowControlArea, WindowControls, WindowDecorations, WindowParams, WindowVisibility,
    WindowingRequest, accesskit, size,
};
use raw_window_handle::{
    DisplayHandle, HandleError, HasDisplayHandle, HasWindowHandle, WindowHandle,
};

thread_local! {
    /// When the window underneath last returned from drawing a scene, which
    /// is gpui's present.
    static LAST_PRESENT: Cell<Option<Instant>> = const { Cell::new(None) };
}

/// When a window last finished presenting a frame, for the notes app to time
/// a change up to the present of the frame that shows it.
pub fn last_present() -> Option<Instant> {
    LAST_PRESENT.get()
}

/// A platform whose windows are those of the platform it wraps, each laid out
/// as if it were `design` logical pixels.
pub struct FitPlatform {
    inner: Rc<dyn Platform>,
    design: Size<Pixels>,
}

impl FitPlatform {
    pub fn new(inner: Rc<dyn Platform>, design: Size<Pixels>) -> Self {
        Self { inner, design }
    }
}

/// How long one logical pixel of `design` is in a window of `real` logical
/// pixels: the ratio that makes the whole design fit, as `bench.js` scales a
/// page by the smaller of the two.
fn ratio(design: Size<Pixels>, real: Size<Pixels>) -> f32 {
    if real.width <= Pixels::ZERO || real.height <= Pixels::ZERO {
        return 1.;
    }
    (real.width / design.width).min(real.height / design.height)
}

/// The design's size, longer on one axis when the window's shape is not the
/// design's.
fn design_size(design: Size<Pixels>, real: Size<Pixels>) -> Size<Pixels> {
    let by = 1. / ratio(design, real);
    size(real.width * by, real.height * by)
}

fn scale_point(point: Point<Pixels>, by: f32) -> Point<Pixels> {
    gpui::point(point.x * by, point.y * by)
}

fn scale_bounds(bounds: Bounds<Pixels>, by: f32) -> Bounds<Pixels> {
    Bounds::new(
        scale_point(bounds.origin, by),
        size(bounds.size.width * by, bounds.size.height * by),
    )
}

/// `input`, which the window reported in its own logical pixels, in the
/// design's, where one of them is `by` of the window's long.
fn design_input(input: PlatformInput, by: f32) -> PlatformInput {
    let to = |position: Point<Pixels>| scale_point(position, 1. / by);
    match input {
        PlatformInput::MouseDown(event) => PlatformInput::MouseDown(MouseDownEvent {
            position: to(event.position),
            ..event
        }),
        PlatformInput::MouseUp(event) => PlatformInput::MouseUp(MouseUpEvent {
            position: to(event.position),
            ..event
        }),
        PlatformInput::MousePressure(event) => PlatformInput::MousePressure(MousePressureEvent {
            position: to(event.position),
            ..event
        }),
        PlatformInput::MouseMove(event) => PlatformInput::MouseMove(MouseMoveEvent {
            position: to(event.position),
            ..event
        }),
        PlatformInput::MouseExited(event) => PlatformInput::MouseExited(MouseExitEvent {
            position: to(event.position),
            ..event
        }),
        PlatformInput::Scroll(event) => PlatformInput::Scroll(ScrollEvent {
            position: to(event.position),
            delta: match event.delta {
                ScrollDelta::Pixels(delta) => ScrollDelta::Pixels(to(delta)),
                lines @ ScrollDelta::Lines(_) => lines,
            },
            ..event
        }),
        PlatformInput::Pinch(event) => PlatformInput::Pinch(PinchEvent {
            position: to(event.position),
            ..event
        }),
        PlatformInput::LongPress(event) => PlatformInput::LongPress(LongPressEvent {
            start_position: to(event.start_position),
            position: to(event.position),
            ..event
        }),
        PlatformInput::TouchDrag(event) => PlatformInput::TouchDrag(TouchDragEvent {
            start_position: to(event.start_position),
            position: to(event.position),
            ..event
        }),
        PlatformInput::Touch(event) => PlatformInput::Touch(TouchEvent {
            position: to(event.position),
            predicted_position: event.predicted_position.map(to),
            ..event
        }),
        PlatformInput::FileDrop(event) => PlatformInput::FileDrop(match event {
            FileDropEvent::Entered { position, paths } => FileDropEvent::Entered {
                position: to(position),
                paths,
            },
            FileDropEvent::Pending { position } => FileDropEvent::Pending {
                position: to(position),
            },
            FileDropEvent::Submit { position } => FileDropEvent::Submit {
                position: to(position),
            },
            ended @ (FileDropEvent::Exited | FileDropEvent::Ended) => ended,
        }),
        other => other,
    }
}

/// A window of the platform underneath, which tells gpui that it is as large
/// as the design.
struct FitWindow {
    inner: Box<dyn PlatformWindow>,
    design: Size<Pixels>,
    /// The ratio of the window's size when it last changed, for the callbacks
    /// that cannot ask the window underneath.
    by: Rc<Cell<f32>>,
}

impl FitWindow {
    fn ratio(&self) -> f32 {
        ratio(self.design, self.inner.content_size())
    }
}

impl Platform for FitPlatform {
    /// Opens a window of the platform underneath with `options` as they are.
    /// A compositor that makes every window fill its output, as cage does,
    /// gives it the output's size whatever it asks for.
    fn open_window(
        &self,
        handle: AnyWindowHandle,
        options: WindowParams,
    ) -> Result<Box<dyn PlatformWindow>> {
        let inner = self.inner.open_window(handle, options)?;
        let by = Rc::new(Cell::new(ratio(self.design, inner.content_size())));
        Ok(Box::new(FitWindow {
            inner,
            design: self.design,
            by,
        }))
    }

    fn platform_info(&self) -> PlatformInfo {
        self.inner.platform_info()
    }

    fn background_executor(&self) -> BackgroundExecutor {
        self.inner.background_executor()
    }

    fn foreground_executor(&self) -> ForegroundExecutor {
        self.inner.foreground_executor()
    }

    fn text_system(&self) -> Arc<dyn PlatformTextSystem> {
        self.inner.text_system()
    }

    fn keyboard_layout(&self) -> Box<dyn PlatformKeyboardLayout> {
        self.inner.keyboard_layout()
    }

    fn keyboard_mapper(&self) -> Rc<dyn PlatformKeyboardMapper> {
        self.inner.keyboard_mapper()
    }

    fn on_keyboard_layout_change(&self, callback: Box<dyn FnMut()>) {
        self.inner.on_keyboard_layout_change(callback)
    }

    fn on_thermal_state_change(&self, callback: Box<dyn FnMut()>) {
        self.inner.on_thermal_state_change(callback)
    }

    fn thermal_state(&self) -> ThermalState {
        self.inner.thermal_state()
    }

    fn power_mode(&self) -> PowerMode {
        self.inner.power_mode()
    }

    fn on_power_mode_change(&self, callback: Box<dyn FnMut()>) {
        self.inner.on_power_mode_change(callback)
    }

    fn prevent_idle_sleep(&self, reason: &str) -> Task<Result<ActivityGuard>> {
        self.inner.prevent_idle_sleep(reason)
    }

    fn run(&self, on_finish_launching: Box<dyn FnOnce()>) {
        self.inner.run(on_finish_launching)
    }

    fn quit(&self) {
        self.inner.quit()
    }

    fn set_initial_windowing(&self, request: WindowingRequest) {
        self.inner.set_initial_windowing(request)
    }

    fn request_windowing(&self, request: WindowingRequest) -> Task<Result<()>> {
        self.inner.request_windowing(request)
    }

    fn compositor_name(&self) -> &'static str {
        self.inner.compositor_name()
    }

    fn graphical_environment(&self) -> Option<GraphicalEnvironment> {
        self.inner.graphical_environment()
    }

    fn restart(&self, binary_path: Option<PathBuf>, arguments: Vec<OsString>) {
        self.inner.restart(binary_path, arguments)
    }

    fn activate(&self, ignoring_other_apps: bool) {
        self.inner.activate(ignoring_other_apps)
    }

    fn hide(&self) {
        self.inner.hide()
    }

    fn hide_other_apps(&self) {
        self.inner.hide_other_apps()
    }

    fn unhide_other_apps(&self) {
        self.inner.unhide_other_apps()
    }

    fn primary_display(&self) -> Option<Rc<dyn PlatformDisplay>> {
        self.inner.primary_display()
    }

    fn displays(&self) -> Vec<Rc<dyn PlatformDisplay>> {
        self.inner.displays()
    }

    fn on_displays_changed(&self, callback: Box<dyn FnMut()>) {
        self.inner.on_displays_changed(callback)
    }

    fn is_screen_capture_supported(&self) -> bool {
        self.inner.is_screen_capture_supported()
    }

    fn screen_capture_sources(
        &self,
    ) -> oneshot::Receiver<Result<Vec<Rc<dyn gpui::ScreenCaptureSource>>>> {
        self.inner.screen_capture_sources()
    }

    fn active_window(&self) -> Option<AnyWindowHandle> {
        self.inner.active_window()
    }

    fn window_stack(&self) -> Option<Vec<AnyWindowHandle>> {
        self.inner.window_stack()
    }

    fn open_url(&self, url: &str) {
        self.inner.open_url(url)
    }

    fn on_open_urls(&self, callback: Box<dyn FnMut(Vec<String>)>) {
        self.inner.on_open_urls(callback)
    }

    fn prompt_for_paths(
        &self,
        options: PathPromptOptions,
    ) -> oneshot::Receiver<Result<Option<Vec<PathBuf>>>> {
        self.inner.prompt_for_paths(options)
    }

    fn prompt_for_new_path(
        &self,
        directory: &Path,
        suggested_name: Option<&str>,
    ) -> oneshot::Receiver<Result<Option<PathBuf>>> {
        self.inner.prompt_for_new_path(directory, suggested_name)
    }

    fn can_select_mixed_files_and_dirs(&self) -> bool {
        self.inner.can_select_mixed_files_and_dirs()
    }

    fn reveal_path(&self, path: &Path) {
        self.inner.reveal_path(path)
    }

    fn open_with_system(&self, path: &Path) {
        self.inner.open_with_system(path)
    }

    fn on_quit(&self, callback: Box<dyn FnMut() -> bool>) {
        self.inner.on_quit(callback)
    }

    fn on_reopen(&self, callback: Box<dyn FnMut()>) {
        self.inner.on_reopen(callback)
    }

    fn on_system_sleep(&self, callback: Box<dyn FnMut()>) {
        self.inner.on_system_sleep(callback)
    }

    fn on_system_wake(&self, callback: Box<dyn FnMut()>) {
        self.inner.on_system_wake(callback)
    }

    fn set_app_identity(&self, identifier: &str, name: &str) {
        self.inner.set_app_identity(identifier, name)
    }

    fn show_system_notification(&self, notification: SystemNotification) {
        self.inner.show_system_notification(notification)
    }

    fn dismiss_system_notification(&self, tag: &str) -> Task<()> {
        self.inner.dismiss_system_notification(tag)
    }

    fn on_system_notification_response(
        &self,
        callback: Box<dyn FnMut(SystemNotificationResponse)>,
    ) {
        self.inner.on_system_notification_response(callback)
    }

    fn on_app_menu_action(&self, callback: Box<dyn FnMut(&dyn Action)>) {
        self.inner.on_app_menu_action(callback)
    }

    fn on_will_open_app_menu(&self, callback: Box<dyn FnMut()>) {
        self.inner.on_will_open_app_menu(callback)
    }

    fn on_validate_app_menu_command(&self, callback: Box<dyn FnMut(&dyn Action) -> bool>) {
        self.inner.on_validate_app_menu_command(callback)
    }

    fn app_path(&self) -> Result<PathBuf> {
        self.inner.app_path()
    }

    fn set_menus(&self, menus: Vec<Menu>, keymap: &Keymap) {
        self.inner.set_menus(menus, keymap)
    }

    fn get_menus(&self) -> Option<Vec<OwnedMenu>> {
        self.inner.get_menus()
    }

    fn set_dock_menu(&self, menu: Vec<MenuItem>, keymap: &Keymap) {
        self.inner.set_dock_menu(menu, keymap)
    }

    fn add_recent_document(&self, path: &Path) {
        self.inner.add_recent_document(path)
    }

    fn path_for_auxiliary_executable(&self, name: &str) -> Result<PathBuf> {
        self.inner.path_for_auxiliary_executable(name)
    }

    fn set_cursor_style(&self, style: CursorStyle) {
        self.inner.set_cursor_style(style)
    }

    fn hide_cursor_until_mouse_moves(&self) {
        self.inner.hide_cursor_until_mouse_moves()
    }

    fn is_cursor_visible(&self) -> bool {
        self.inner.is_cursor_visible()
    }

    fn should_auto_hide_scrollbars(&self) -> bool {
        self.inner.should_auto_hide_scrollbars()
    }

    fn write_credentials(&self, url: &str, username: &str, password: &[u8]) -> Task<Result<()>> {
        self.inner.write_credentials(url, username, password)
    }

    fn read_credentials(&self, url: &str) -> Task<Result<Option<(String, Vec<u8>)>>> {
        self.inner.read_credentials(url)
    }

    fn delete_credentials(&self, url: &str) -> Task<Result<()>> {
        self.inner.delete_credentials(url)
    }

    fn window_appearance(&self) -> WindowAppearance {
        self.inner.window_appearance()
    }

    fn button_layout(&self) -> Option<WindowButtonLayout> {
        self.inner.button_layout()
    }

    fn text_scale_factor(&self) -> f32 {
        self.inner.text_scale_factor()
    }

    fn on_text_scale_factor_change(&self, callback: Box<dyn FnMut()>) {
        self.inner.on_text_scale_factor_change(callback)
    }

    fn register_url_scheme(&self, url: &str) -> Task<Result<()>> {
        self.inner.register_url_scheme(url)
    }

    fn read_from_primary(&self) -> Option<ClipboardItem> {
        self.inner.read_from_primary()
    }

    fn write_to_primary(&self, item: ClipboardItem) {
        self.inner.write_to_primary(item)
    }

    fn read_from_clipboard(&self) -> Option<ClipboardItem> {
        self.inner.read_from_clipboard()
    }

    fn write_to_clipboard(&self, item: ClipboardItem) {
        self.inner.write_to_clipboard(item)
    }
}

impl HasWindowHandle for FitWindow {
    fn window_handle(&self) -> std::result::Result<WindowHandle<'_>, HandleError> {
        self.inner.window_handle()
    }
}

impl HasDisplayHandle for FitWindow {
    fn display_handle(&self) -> std::result::Result<DisplayHandle<'_>, HandleError> {
        self.inner.display_handle()
    }
}

impl PlatformWindow for FitWindow {
    /// The design's size, longer on one axis when the window's shape is not
    /// the design's.
    fn content_size(&self) -> Size<Pixels> {
        design_size(self.design, self.inner.content_size())
    }

    fn scale_factor(&self) -> f32 {
        self.inner.scale_factor() * self.ratio()
    }

    fn mouse_position(&self) -> Point<Pixels> {
        scale_point(self.inner.mouse_position(), 1. / self.ratio())
    }

    /// Resizes the window underneath to hold `size` of the design's pixels.
    fn resize(&mut self, size: Size<Pixels>) {
        let by = self.ratio();
        self.inner
            .resize(gpui::size(size.width * by, size.height * by))
    }

    /// Hands gpui each new size in the design's pixels, with the scale that
    /// draws it into the window.
    fn on_resize(&self, mut callback: Box<dyn FnMut(Size<Pixels>, f32)>) {
        let (design, by) = (self.design, self.by.clone());
        self.inner.on_resize(Box::new(move |real, scale| {
            by.set(ratio(design, real));
            callback(design_size(design, real), scale * by.get())
        }))
    }

    fn on_input(&self, mut callback: Box<dyn FnMut(PlatformInput) -> DispatchEventResult>) {
        let by = self.by.clone();
        self.inner.on_input(Box::new(move |input| {
            callback(design_input(input, by.get()))
        }))
    }

    fn update_ime_position(&self, bounds: Bounds<Pixels>) {
        self.inner
            .update_ime_position(scale_bounds(bounds, self.ratio()))
    }

    fn show_window_menu(&self, position: Point<Pixels>) {
        self.inner
            .show_window_menu(scale_point(position, self.ratio()))
    }

    fn set_input_region(&self, region: Option<&[Bounds<Pixels>]>) {
        let by = self.ratio();
        let region = region.map(|region| {
            region
                .iter()
                .map(|&bounds| scale_bounds(bounds, by))
                .collect::<Vec<_>>()
        });
        self.inner.set_input_region(region.as_deref())
    }

    fn set_exclusive_zone(&self, zone: Pixels) {
        self.inner.set_exclusive_zone(zone * self.ratio())
    }

    fn set_client_inset(&self, inset: Pixels) {
        self.inner.set_client_inset(inset * self.ratio())
    }

    fn set_client_corner_radii(&self, radii: Corners<Pixels>) {
        let by = self.ratio();
        self.inner
            .set_client_corner_radii(radii.map(|radius| *radius * by))
    }

    fn bounds(&self) -> Bounds<Pixels> {
        self.inner.bounds()
    }

    fn is_maximized(&self) -> bool {
        self.inner.is_maximized()
    }

    fn window_bounds(&self) -> WindowBounds {
        self.inner.window_bounds()
    }

    fn inner_window_bounds(&self) -> WindowBounds {
        self.inner.inner_window_bounds()
    }

    fn appearance(&self) -> WindowAppearance {
        self.inner.appearance()
    }

    fn display(&self) -> Option<Rc<dyn PlatformDisplay>> {
        self.inner.display()
    }

    fn modifiers(&self) -> Modifiers {
        self.inner.modifiers()
    }

    fn capslock(&self) -> Capslock {
        self.inner.capslock()
    }

    fn set_input_handler(&mut self, input_handler: PlatformInputHandler) {
        self.inner.set_input_handler(input_handler)
    }

    fn take_input_handler(&mut self) -> Option<PlatformInputHandler> {
        self.inner.take_input_handler()
    }

    fn prompt(
        &self,
        level: PromptLevel,
        msg: &str,
        detail: Option<&str>,
        answers: &[PromptButton],
    ) -> Option<oneshot::Receiver<usize>> {
        self.inner.prompt(level, msg, detail, answers)
    }

    fn activate(&self) {
        self.inner.activate()
    }

    fn request_attention(&self) {
        self.inner.request_attention()
    }

    fn is_active(&self) -> bool {
        self.inner.is_active()
    }

    fn visibility(&self) -> WindowVisibility {
        self.inner.visibility()
    }

    fn is_hovered(&self) -> bool {
        self.inner.is_hovered()
    }

    fn set_title(&mut self, title: &str) {
        self.inner.set_title(title)
    }

    fn set_app_id(&mut self, app_id: &str) {
        self.inner.set_app_id(app_id)
    }

    fn set_background_appearance(&self, background_appearance: WindowBackgroundAppearance) {
        self.inner.set_background_appearance(background_appearance)
    }

    fn background_appearance(&self) -> WindowBackgroundAppearance {
        self.inner.background_appearance()
    }

    fn is_subpixel_rendering_supported(&self) -> bool {
        self.inner.is_subpixel_rendering_supported()
    }

    fn minimize(&self) {
        self.inner.minimize()
    }

    fn zoom(&self) {
        self.inner.zoom()
    }

    fn toggle_fullscreen(&self) {
        self.inner.toggle_fullscreen()
    }

    fn is_fullscreen(&self) -> bool {
        self.inner.is_fullscreen()
    }

    fn on_request_frame(&self, callback: Box<dyn FnMut(RequestFrameOptions)>) {
        self.inner.on_request_frame(callback)
    }

    fn on_active_status_change(&self, callback: Box<dyn FnMut(bool)>) {
        self.inner.on_active_status_change(callback)
    }

    fn on_visibility_change(&self, callback: Box<dyn FnMut(WindowVisibility)>) {
        self.inner.on_visibility_change(callback)
    }

    fn on_hover_status_change(&self, callback: Box<dyn FnMut(bool)>) {
        self.inner.on_hover_status_change(callback)
    }

    fn on_moved(&self, callback: Box<dyn FnMut()>) {
        self.inner.on_moved(callback)
    }

    fn on_display_changed(&self, callback: Box<dyn FnMut()>) {
        self.inner.on_display_changed(callback)
    }

    fn on_should_close(&self, callback: Box<dyn FnMut() -> bool>) {
        self.inner.on_should_close(callback)
    }

    fn on_close(&self, callback: Box<dyn FnOnce()>) {
        self.inner.on_close(callback)
    }

    fn on_hit_test_window_control(&self, callback: Box<dyn FnMut() -> Option<WindowControlArea>>) {
        self.inner.on_hit_test_window_control(callback)
    }

    fn on_appearance_changed(&self, callback: Box<dyn FnMut()>) {
        self.inner.on_appearance_changed(callback)
    }

    fn on_button_layout_changed(&self, callback: Box<dyn FnMut()>) {
        self.inner.on_button_layout_changed(callback)
    }

    fn draw(&self, scene: &Scene) {
        self.inner.draw(scene);
        LAST_PRESENT.set(Some(Instant::now()));
    }

    fn schedule_frame(&self) {
        self.inner.schedule_frame()
    }

    fn sprite_atlas(&self) -> Arc<dyn PlatformAtlas> {
        self.inner.sprite_atlas()
    }

    fn start_window_move(&self) {
        self.inner.start_window_move()
    }

    fn can_start_external_drag(&self) -> bool {
        self.inner.can_start_external_drag()
    }

    fn start_external_drag(&self, payload: &ExternalDragPayload) -> bool {
        self.inner.start_external_drag(payload)
    }

    fn start_window_resize(&self, edge: ResizeEdge) {
        self.inner.start_window_resize(edge)
    }

    #[cfg(target_os = "linux")]
    fn set_exclusive_edge(&self, edge: gpui::layer_shell::Anchor) {
        self.inner.set_exclusive_edge(edge)
    }

    fn window_decorations(&self) -> Decorations {
        self.inner.window_decorations()
    }

    fn request_decorations(&self, decorations: WindowDecorations) {
        self.inner.request_decorations(decorations)
    }

    fn window_controls(&self) -> WindowControls {
        self.inner.window_controls()
    }

    fn gpu_specs(&self) -> Option<GpuSpecs> {
        self.inner.gpu_specs()
    }

    fn play_system_bell(&self) {
        self.inner.play_system_bell()
    }

    fn a11y_init(&self, callbacks: A11yCallbacks) {
        self.inner.a11y_init(callbacks)
    }

    fn a11y_tree_update(&self, tree_update: accesskit::TreeUpdate) {
        self.inner.a11y_tree_update(tree_update)
    }

    fn a11y_update_window_bounds(&self) {
        self.inner.a11y_update_window_bounds()
    }
}
