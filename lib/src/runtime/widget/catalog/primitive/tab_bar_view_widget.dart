import 'package:flutter/material.dart';

import '../../../util/props_resolver.dart';

/// `tab_bar_view` — Builds a [TabBarView] that shares its nearest default tab controller.
///
/// ```yaml
/// _type: tab_bar_view
/// physics: never
/// _children:
///   - { _type: text, value: a }
///   - { _type: text, value: b }
/// ```
///
/// Props:
/// - `physics` (`scrollPhysics`, default `null`) — scroll physics. Values: never | bouncing | clamping | always.
/// - `keep_alive` (`flag`, default `false`) — preserve each mounted page's state while it is off-screen.
///
/// Child: `_children`.
final class TabBarViewWidget {
  const TabBarViewWidget._();

  static Widget build(
    BuildContext context,
    Map<String, Object?> props,
    List<Widget> children,
  ) {
    final keepAlive = PropsResolver.flag(props['keep_alive']) ?? false;
    return TabBarView(
      physics: PropsResolver.scrollPhysics(props['physics']),
      children: keepAlive
          ? [for (final child in children) _KeepAliveTabPage(child: child)]
          : children,
    );
  }
}

class _KeepAliveTabPage extends StatefulWidget {
  const _KeepAliveTabPage({required this.child});

  final Widget child;

  @override
  State<_KeepAliveTabPage> createState() => _KeepAliveTabPageState();
}

class _KeepAliveTabPageState extends State<_KeepAliveTabPage>
    with AutomaticKeepAliveClientMixin<_KeepAliveTabPage> {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}
