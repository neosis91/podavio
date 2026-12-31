(function () {
  var script = document.currentScript;
  if (!script) return;
  var jsonUrl = new URL("../latest.json", script.src);
  var releaseUrl = "https://api.github.com/repos/neosis91/podavio/releases/latest";
  var suffixes = {
    "android-arm64-v8a": "-android-arm64-v8a.apk",
    "android-armeabi-v7a": "-android-armeabi-v7a.apk",
    "android-x86_64": "-android-x86_64.apk",
    "android-universal": "-android-universal.apk",
    "android-wear": "-android-wear.apk",
    "linux-x64": "-x86_64.AppImage",
    "windows-x64": "-windows-x64.msi",
    "windows-zip": "-windows-x64.zip",
  };

  function apply(data) {
    var version = data && data.version;
    document.querySelectorAll("[data-version]").forEach(function (node) {
      if (!version) return;
      var slot = node.querySelector("span");
      if (slot) slot.textContent = version;
      node.hidden = false;
    });

    var notes = document.querySelector("[data-notes]");
    if (notes && data && data.notes) {
      var baked = notes.getAttribute("data-notes-version");
      if (!(baked && baked === version && notes.childElementCount)) {
        var items = Array.isArray(data.notes) ? data.notes : [data.notes];
        notes.replaceChildren();
        items.forEach(function (item) {
          if (!item) return;
          var line = document.createElement("li");
          line.textContent = item;
          notes.appendChild(line);
        });
      }
      if (notes.childElementCount) notes.hidden = false;
    }

    var files = (data && data.files) || {};
    document.querySelectorAll("[data-file]").forEach(function (link) {
      var path = files[link.getAttribute("data-file")];
      if (!path) return;
      link.href = /^https?:/i.test(path) ? path : new URL(path, jsonUrl).href;
      link.removeAttribute("aria-disabled");
      var label = link.getAttribute("data-label");
      if (label) link.textContent = label;
    });
  }

  function fromGitHub(payload) {
    var tag = payload && payload.tag_name;
    if (!tag) return null;
    var notes = [];
    String(payload.body || "").split("\n").forEach(function (line) {
      var trimmed = line.trim();
      if (trimmed.indexOf("- ") === 0 || trimmed.indexOf("* ") === 0) {
        notes.push(trimmed.slice(2).trim());
      }
    });
    var files = {};
    (payload.assets || []).forEach(function (asset) {
      var name = asset && asset.name;
      var url = asset && asset.browser_download_url;
      if (!name || !url) return;
      Object.keys(suffixes).forEach(function (key) {
        var suffix = suffixes[key];
        if (name.slice(-suffix.length) === suffix) files[key] = url;
      });
    });
    if (!Object.keys(files).length) return null;
    return {
      version: String(tag).replace(/^v/, ""),
      notes: notes,
      files: files,
    };
  }

  function fromSite() {
    return fetch(jsonUrl, { cache: "no-store" })
      .then(function (response) {
        if (!response.ok) throw new Error(String(response.status));
        return response.json();
      })
      .then(apply);
  }

  fetch(releaseUrl, {
    headers: { Accept: "application/vnd.github+json" },
  })
    .then(function (response) {
      if (!response.ok) throw new Error(String(response.status));
      return response.json();
    })
    .then(function (payload) {
      var release = fromGitHub(payload);
      if (!release) throw new Error("empty");
      apply(release);
    })
    .catch(fromSite);
})();
