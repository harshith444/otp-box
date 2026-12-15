# Shared by build.sh and test.sh.
# Some Macs keep a leftover Apple file that clashes with its newer copy and breaks every Swift build.
# When both exist, hide the old one from the compiler. Nothing on the Mac is changed.
mkdir -p build
SWIFT=(swiftc -swift-version 5 -target "$(uname -m)-apple-macosx15.0" -lsqlite3 -module-cache-path build/cache)
D="$(xcode-select -p)/usr/include/swift"
if [ -f "$D/module.modulemap" ] && [ -f "$D/bridging.modulemap" ]; then
  : > build/empty.modulemap
  cat > build/overlay.yaml <<Y
{"version":0,"roots":[{"type":"directory","name":"$D","contents":[{"type":"file","name":"module.modulemap","external-contents":"$PWD/build/empty.modulemap"}]}]}
Y
  SWIFT+=(-vfsoverlay build/overlay.yaml -Xcc -ivfsoverlay -Xcc build/overlay.yaml)
fi
