import QtQuick

// Stands in for qs.Ui's KeyboardPanel in the harness. The real one is a layer
// shell window, which needs a Wayland compositor; the panel's logic does not,
// so the harness gives its content a plain Item to live in instead. Same
// properties and sizing helpers the widget uses, nothing else.
Item {
  id: root
  required property Item anchorItem
  required property QtObject bar
  property var owner: null
  // Bound to the panel's `opened`; the stand-in is only the popup, so it has
  // the property and not the controller behind it.
  property bool open: false
  property bool centerOnBar: false
  property Item focusTarget: null
  property int contentWidth: 280
  property int contentHeight: 200
  width: contentWidth
  height: contentHeight
  default property alias contentItem: contentHolder.children

  // qs.Ui's Panel owns opened / open() / close(); this stand-in is only the
  // popup the panel draws into, so it keeps the `open` property that binds to
  // it and nothing else.

  function fittedContentWidth(width, cap) {
    var desired = Math.max(1, Number(width) || 1)
    return Math.round(cap !== undefined && Number(cap) > 0 ? Math.min(desired, Number(cap)) : desired)
  }
  function fittedContentHeight(implicitHeight, cap) {
    var desired = Math.max(1, Number(implicitHeight) || 1)
    return Math.round(cap !== undefined && Number(cap) > 0 ? Math.min(desired, Number(cap)) : desired)
  }

  Item {
    id: contentHolder
    anchors.fill: parent
  }
}
