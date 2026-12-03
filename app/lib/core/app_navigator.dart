import 'package:flutter/widgets.dart';

/// Lets code outside the widget tree (e.g. a tapped notification) open a page.
final GlobalKey<NavigatorState> appNavigatorKey = GlobalKey<NavigatorState>();
