extension PreviewPage {
    /// The same as `FITSPlane.limits`, for a part of an image. On its own for the tests to compare the two.
    static let cutsScript = #"""
      // The range of values to spread between black and white: of `n` pixels, given by a function of their number
      function limits(n, at, interval) {
        // An odd step, not to follow the columns of the image
        var step = Math.max(1, Math.floor(n / 50000)) | 1, sample = [], i, v;
        for (i = 0; i < n; i += step) { v = at(i); if (isFinite(v)) sample.push(v); }
        sample = Float64Array.from(sample).sort();
        var count = sample.length, first = sample[0], last = sample[count - 1], range;
        if (!(first < last)) { v = count ? first : 0; return [v - 1, v + 1]; }
        if (interval === 'minmax') {
          range = [Infinity, -Infinity];
          for (i = 0; i < n; i++) { v = at(i); if (v < range[0]) range[0] = v; if (v > range[1]) range[1] = v; }
        } else if (interval === 'percentile') {
          range = [sample[Math.floor(count / 200)], sample[count - 1 - Math.floor(count / 200)]];
        } else {
          range = zscale(sample);
        }
        return range[0] < range[1] ? range : [first, last];
      }

      function zscale(sorted) {
        var step = Math.max(1, Math.floor(sorted.length / 1000)), values = sorted.filter(function (v, i) { return i % step === 0; }), n = values.length, i, j;
        if (n <= 5) return [sorted[0], sorted[sorted.length - 1]];
        var center = Math.floor((n - 1) / 2), median = n % 2 ? values[center] : (values[center] + values[center + 1]) / 2;
        var least = Math.max(5, Math.floor(n / 2)), reach = Math.floor(Math.max(1, Math.floor(n / 100)) / 2);
        var good = new Uint8Array(n).fill(1), left = n, slope = 0;
        for (var pass = 0; pass < 5; pass++) {
          var sx = 0, sy = 0, sxx = 0, sxy = 0, count = 0, squares = 0;
          for (i = 0; i < n; i++) if (good[i]) { sx += i; sy += values[i]; sxx += i * i; sxy += i * values[i]; count++; }
          var determinant = count * sxx - sx * sx;
          if (determinant === 0) break;
          slope = (count * sxy - sx * sy) / determinant;
          var intercept = (sy - slope * sx) / count;
          var residuals = values.map(function (v, i) { return Math.abs(v - intercept - slope * i); });
          for (i = 0; i < n; i++) if (good[i]) squares += residuals[i] * residuals[i];
          var threshold = 2.5 * Math.sqrt(squares / count), next = new Uint8Array(n).fill(1), now = 0;
          for (i = 0; i < n; i++) {
            if (residuals[i] > threshold) for (j = Math.max(0, i - reach); j <= Math.min(n - 1, i + reach); j++) next[j] = 0;
            else if (!good[i]) next[i] = 0;
          }
          for (i = 0; i < n; i++) now += next[i];
          var isDone = now < least || now === left;
          left = now;
          if (isDone) break;
          good = next;
        }
        if (left < least) return [values[0], values[n - 1]];
        slope /= 0.25;
        return [Math.max(values[0], median - center * slope), Math.min(values[n - 1], median + (n - 1 - center) * slope)];
      }
    """#

    /// Cuts, stretch, colours, zoom, readout, grids and spectral lines for the images. Goes inside the function of `script`.
    static let imageScript = cutsScript + #"""

      var RAD = Math.PI / 180;

      var COLOURS = \#(Colormap.script);

      // The colour for each of 256 levels, with its bytes as the canvas has them
      function palette(name) {
        var stops = COLOURS[name].split(' ').map(function (s) { return parseInt(s, 16); }), out = new Uint32Array(256);
        for (var i = 0; i < 256; i++) {
          var at = i / 255 * (stops.length - 1), k = Math.min(Math.floor(at), stops.length - 2), t = at - k;
          var c = [16, 8, 0].map(function (shift) { var a = stops[k] >> shift & 255, b = stops[k + 1] >> shift & 255; return Math.round(a + (b - a) * t); });
          out[i] = 0xff000000 | c[2] << 16 | c[1] << 8 | c[0];
        }
        return out;
      }

      // Longitude and latitude in degrees for pixels of the file, counted from 1
      function skyAt(sky, px, py) {
        var u = px - sky.pixel[0], v = py - sky.pixel[1], du = 0, dv = 0;
        sky.a.forEach(function (t) { du += t.c * Math.pow(u, t.i) * Math.pow(v, t.j); });
        sky.b.forEach(function (t) { dv += t.c * Math.pow(u, t.i) * Math.pow(v, t.j); });
        u += du; v += dv;
        var x = sky.matrix[0] * u + sky.matrix[1] * v, y = sky.matrix[2] * u + sky.matrix[3] * v;
        if (sky.xi.length) {
          var radius = Math.hypot(x, y);
          var sum = function (terms) { return terms.reduce(function (s, t) { return s + t.c * Math.pow(x, t.i) * Math.pow(y, t.j) * Math.pow(radius, t.k); }, 0); };
          var corrected = [sum(sky.xi), sum(sky.eta)];
          x = corrected[0]; y = corrected[1];
        }
        x *= RAD; y *= RAD;
        var r = Math.hypot(x, y), d;
        if (r === 0) return sky.center.slice();
        switch (sky.projection) {
          case 'TAN': d = Math.atan(r); break;
          case 'SIN': d = Math.asin(r); break;
          case 'ARC': d = r; break;
          case 'STG': d = 2 * Math.atan(r / 2); break;
          case 'ZEA': d = 2 * Math.asin(r / 2); break;
          case 'ZPN':
            d = r;
            for (var k = 0; k < 20; k++) {
              var f = -r, slope = 0;
              for (var m = 9; m >= 0; m--) { f += sky.radial[m] * Math.pow(d, m); if (m) slope += m * sky.radial[m] * Math.pow(d, m - 1); }
              if (!slope) break;
              d -= f / slope;
              if (Math.abs(f) < 1e-14) break;
            }
        }
        if (!isFinite(d)) return null;
        var d0 = sky.center[1] * RAD, sx = x / r * Math.sin(d), sy = y / r * Math.sin(d), c = Math.cos(d);
        var lat = Math.asin(Math.max(-1, Math.min(1, c * Math.sin(d0) + sy * Math.cos(d0))));
        var lon = sky.center[0] + Math.atan2(sx, c * Math.cos(d0) - sy * Math.sin(d0)) / RAD;
        return [((lon % 360) + 360) % 360, lat / RAD];
      }

      // 12:34:56.7, rounded before splitting, for no 60 to appear in it
      function sexagesimal(value, digits, sign) {
        var k = Math.pow(10, digits), t = Math.round(Math.abs(value) * 3600 * k), s = t % (60 * k), m = Math.floor(t / (60 * k));
        var text = (s / k).toFixed(digits);
        if (s / k < 10) text = '0' + text;
        var h = Math.floor(m / 60); m = m % 60;
        return (value < 0 ? '−' : sign ? '+' : '') + (h < 10 ? '0' : '') + h + ':' + (m < 10 ? '0' : '') + m + ':' + text;
      }

      function setupImage(box) {
        var scripts = box.querySelectorAll('script'), frame = box.querySelector('.frame'), img = frame.querySelector('img');
        if (scripts.length < 2) return;
        var data = JSON.parse(scripts[0].textContent);
        if (!data) return;
        var W = data.width, H = data.height, bin = data.binning;
        var codes = null, values = null, source = null, histogram = null, canvas = null;
        var full = [0, 0, W, H], view = full.slice(), plane = data.current, preset = data.interval, cuts = data.cuts[plane][preset].slice(), stretch = data.stretch, inverted = data.inverted;
        var pixelGrid = data.pixelGrid, skyGrid = !!data.sky && data.skyGrid, compass = !!data.sky && data.compass, colours = data.colours;
        var start = null, lines = null, local = data.local, pans = data.drag === 'pan';

        // The pixels are only unpacked when needed, for the page to open quickly
        function load() {
          if (codes) return;
          var text = atob(scripts[1].textContent), n = W * H * data.planes.length;
          codes = new Uint16Array(n);
          for (var i = 0; i < n; i++) codes[i] = text.charCodeAt(2 * i) | text.charCodeAt(2 * i + 1) << 8;
          values = new Float64Array(65535);
          var c = data.coding;
          for (i = 0; i < 65535; i++) values[i] = c[1] === 0 ? c[0] + i : c[0] + c[1] * Math.sinh(c[2] + i / 65534 * (c[3] - c[2]));
        }

        var bar = document.createElement('div'), tools = document.createElement('div');
        bar.className = tools.className = 'bar';
        function button(text, action) {
          var b = document.createElement('button');
          b.textContent = text;
          b.addEventListener('click', function () { action(b); });
          bar.appendChild(b);
          return b;
        }
        function label(text) { var s = document.createElement('span'); s.textContent = text; bar.appendChild(s); }
        function choice(title, names, current, action) {
          label(title);
          var all = names.map(function (pair) {
            var b = button(pair[1], function () { action(pair[0]); select(pair[0]); });
            b.value = pair[0];
            return b;
          });
          function select(name) { all.forEach(function (b) { b.classList.toggle('on', b.value === name); }); }
          select(current);
          return select;
        }
        var selectCuts = choice('Cuts:', [['zscale', 'zscale'], ['percentile', '99%'], ['minmax', 'Full']], data.interval, function (name) { preset = name; cuts = automatic(); paint(); });
        var localButton = button('Local', function () {
          setLocal(!local);
          if (local) { preset = preset || data.interval; cuts = automatic(); } else preset = null;
          // Turned off, it leaves the cuts as they are, as if set by hand
          selectCuts(preset || '');
          paint();
        });
        localButton.title = 'Cuts for the part of the image in sight';
        localButton.classList.toggle('on', local);
        function setLocal(on) { local = on; localButton.classList.toggle('on', on); }
        // The cuts chosen, of the part in sight if they are to be local
        function automatic() {
          if (!local || isFull()) return data.cuts[plane][preset].slice();
          load();
          var x0 = Math.floor(view[0]), x1 = Math.min(W, Math.ceil(view[0] + view[2]));
          var y0 = H - Math.min(H, Math.ceil(view[1] + view[3])), y1 = H - Math.floor(view[1]), s = data.section;
          // Without the edges of the detector, unless there is nothing else
          if (s && Math.max(x0, s[0]) < Math.min(x1, s[1]) && Math.max(y0, s[2]) < Math.min(y1, s[3])) {
            x0 = Math.max(x0, s[0]); x1 = Math.min(x1, s[1]); y0 = Math.max(y0, s[2]); y1 = Math.min(y1, s[3]);
          }
          var w = x1 - x0, h = y1 - y0, from = (plane * H + y0) * W + x0;
          return limits(w * h, function (i) { return values[codes[from + Math.floor(i / w) * W + i % w]]; }, preset);
        }
        // Once another part is in sight
        function moved() {
          if (local) cuts = automatic();
          if (local) paint(); else show();
        }
        var selectStretch = choice('Stretch:', [['linear', 'Linear'], ['sqrt', 'Sqrt'], ['asinh', 'Asinh'], ['log', 'Log']], stretch, function (name) { stretch = name; paint(); });
        label('');
        var invert = button('Invert', function (b) { inverted = !inverted; b.classList.toggle('on', inverted); paint(); });
        invert.classList.toggle('on', inverted);
        var maps = document.createElement('div');
        maps.className = 'bar';
        maps.hidden = true;
        button('Colours', function (b) { maps.hidden = !b.classList.toggle('on'); });
        function selectColours(name) {
          colours = name;
          maps.querySelectorAll('button').forEach(function (b) { b.classList.toggle('on', b.value === name); });
        }
        Object.keys(COLOURS).forEach(function (name) {
          var b = document.createElement('button'), swatch = document.createElement('span');
          swatch.className = 'swatch';
          swatch.style.background = 'linear-gradient(to right, #' + COLOURS[name].split(' ').join(', #') + ')';
          b.value = name;
          b.appendChild(swatch);
          b.appendChild(document.createTextNode(name));
          b.addEventListener('click', function () { selectColours(name); paint(); });
          maps.appendChild(b);
        });
        selectColours(colours);
        button('Pixel grid', function (b) { pixelGrid = b.classList.toggle('on'); decorate(); }).classList.toggle('on', pixelGrid);
        if (data.sky) button('Sky grid', function (b) { skyGrid = b.classList.toggle('on'); decorate(); }).classList.toggle('on', skyGrid);
        if (data.sky) {
          var arrows = button('N/E', function (b) { compass = b.classList.toggle('on'); decorate(); });
          arrows.title = 'Arrows to the north and the east';
          arrows.classList.toggle('on', compass);
        }
        choice('Drag:', [['zoom', 'Zoom'], ['pan', 'Pan']], data.drag, function (name) { pans = name === 'pan'; frame.style.cursor = pans ? 'grab' : ''; });
        frame.style.cursor = pans ? 'grab' : '';
        var reset = button('Reset', function () {
          view = full.slice(); setLocal(data.local);
          preset = data.interval; cuts = automatic(); stretch = data.stretch; inverted = data.inverted;
          selectCuts(data.interval); selectStretch(stretch); selectColours(data.colours); invert.classList.toggle('on', inverted);
          paint(); decorate();
        });
        reset.hidden = true;

        var NS = 'http://www.w3.org/2000/svg';
        var chart = document.createElementNS(NS, 'svg'), readout = document.createElement('span');
        chart.setAttribute('class', 'histogram');
        chart.setAttribute('viewBox', '0 0 240 36');
        tools.appendChild(chart);
        readout.className = 'readout';
        readout.textContent = 'drag or pinch over the image to zoom, or the bars on the left to change the cuts';
        tools.appendChild(readout);
        box.insertBefore(bar, frame);
        box.insertBefore(maps, frame);
        if (data.axis && UNITS[data.axis.unit]) {
          var lineBar = document.createElement('div');
          lineBar.className = 'bar';
          lines = lineControls(lineBar, data.axis.unit, data.axis.vacuum, function () {
            var ends = [pixelAt(0, 1), pixelAt(1, 0)].map(function (p) { return axisValue(p[data.axis.vertical ? 1 : 0]); });
            return Math.abs((ends[1] - ends[0]) / (data.axis.vertical ? frame.clientHeight : frame.clientWidth) / ((ends[0] + ends[1]) / 2));
          }, function () { if (lines) decorate(); });
          box.insertBefore(lineBar, frame);
          box.insertBefore(lines.shifter, frame);
        }
        box.insertBefore(tools, frame);
        if (data.planes.length > 1) {
          var planes = document.createElement('div'), slider = document.createElement('input'), title = document.createElement('span');
          planes.className = 'bar';
          slider.type = 'range';
          slider.min = 0; slider.max = data.planes.length - 1; slider.step = 1; slider.value = plane;
          var go = function (n) {
            n = Math.max(0, Math.min(data.planes.length - 1, n));
            title.textContent = data.planes[n];
            slider.value = n;
            if (n === plane) return;
            plane = n;
            histogram = null;
            // Cuts set by hand stay, for the planes to be compared
            if (preset) cuts = automatic();
            later(paint);
          };
          var step = function (text, d) {
            var b = document.createElement('button');
            b.textContent = text;
            b.addEventListener('click', function () { go(plane + d); });
            planes.appendChild(b);
          };
          step('◀', -1);
          planes.appendChild(slider);
          step('▶', 1);
          planes.appendChild(title);
          slider.addEventListener('input', function () { go(+slider.value); });
          title.textContent = data.planes[plane];
          box.insertBefore(planes, frame);
        }
        var overlay = document.createElementNS(NS, 'svg');
        overlay.setAttribute('class', 'over');
        frame.appendChild(overlay);

        // From 0 to 255
        function level(v) {
          var t = (v - cuts[0]) / (cuts[1] - cuts[0]);
          t = t > 0 ? (t < 1 ? t : 1) : 0;
          if (stretch === 'sqrt') t = Math.sqrt(t);
          else if (stretch === 'asinh') t = Math.asinh(t * 10) / Math.asinh(10);
          else if (stretch === 'log') t = Math.log(1 + 1000 * t) / Math.log(1001);
          return Math.round(255 * (inverted ? 1 - t : t));
        }

        // Applies the cuts and the stretch to all the pixels
        function paint() {
          load();
          if (!source) { source = document.createElement('canvas'); source.width = W; source.height = H; }
          var context = source.getContext('2d'), picture = context.createImageData(W, H), out = new Uint32Array(picture.data.buffer);
          var table = new Uint32Array(65536), shades = palette(colours);
          for (var i = 0; i < 65535; i++) table[i] = shades[level(values[i])];
          table[65535] = inverted ? 0xffffffff : 0xff000000;
          for (var y = 0; y < H; y++) {
            var from = (plane * H + y) * W, to = (H - 1 - y) * W;
            for (var x = 0; x < W; x++) out[to + x] = table[codes[from + x]];
          }
          context.putImageData(picture, 0, 0);
          show();
          drawHistogram();
        }

        // Puts the visible part on the screen
        function show() {
          // Until something changes there is only the picture made beforehand
          if (!source) return paint();
          if (!canvas) {
            canvas = document.createElement('canvas');
            frame.insertBefore(canvas, overlay);
            img.style.visibility = 'hidden';
          }
          var r = frame.getBoundingClientRect(), k = window.devicePixelRatio || 1;
          canvas.width = Math.max(1, Math.round(r.width * k)); canvas.height = Math.max(1, Math.round(r.height * k));
          var context = canvas.getContext('2d');
          context.imageSmoothingEnabled = canvas.width < view[2] * 1.5;
          context.imageSmoothingQuality = 'high';
          context.drawImage(source, view[0], view[1], view[2], view[3], 0, 0, canvas.width, canvas.height);
          reset.hidden = isFull() && local === data.local && stretch === data.stretch && inverted === data.inverted && colours === data.colours && cuts.join() === data.cuts[plane][data.interval].join();
        }
        function isFull() { return view.join() === full.join(); }

        // MARK: Histogram, in the codes, which spread the values evenly enough

        function codeOf(value) {
          var c = data.coding;
          return c[1] === 0 ? value - c[0] : (Math.asinh((value - c[0]) / c[1]) - c[2]) / (c[3] - c[2]) * 65534;
        }
        function valueOf(code) {
          var c = data.coding;
          return c[1] === 0 ? c[0] + code : c[0] + c[1] * Math.sinh(c[2] + code / 65534 * (c[3] - c[2]));
        }
        function buildHistogram() {
          load();
          var top = 0, i, counts = new Array(120).fill(0), first = plane * W * H, end = first + W * H;
          // The same scale for all the planes
          for (i = 0; i < codes.length; i++) if (codes[i] !== 65535 && codes[i] > top) top = codes[i];
          for (i = first; i < end; i++) if (codes[i] !== 65535) counts[Math.min(119, Math.floor(codes[i] / (top + 1) * 120))]++;
          var most = Math.log(1 + Math.max.apply(null, counts));
          histogram = {top: top, bars: counts.map(function (n, i) {
            var h = 30 * Math.log(1 + n) / most;
            return '<rect x="' + 2 * i + '" width="2" y="' + (33 - h).toFixed(1) + '" height="' + h.toFixed(1) + '"/>';
          }).join('')};
        }
        function place(value) { return Math.max(0, Math.min(240, codeOf(value) / histogram.top * 240)); }
        function drawHistogram() {
          if (!histogram) buildHistogram();
          var a = place(cuts[0]), b = place(cuts[1]);
          chart.innerHTML = '<rect class="range" x="' + a + '" width="' + Math.max(0, b - a) + '" y="0" height="36"/><g>' + histogram.bars + '</g>'
            + '<line x1="' + a + '" x2="' + a + '" y1="0" y2="36"/><line x1="' + b + '" x2="' + b + '" y1="0" y2="36"/>';
        }

        var grip = null;
        function chartX(event) { var r = chart.getBoundingClientRect(); return (event.clientX - r.left) / r.width * 240; }
        chart.addEventListener('mousedown', function (event) {
          event.preventDefault();
          if (!histogram) buildHistogram();
          var x = chartX(event), a = place(cuts[0]), b = place(cuts[1]), da = Math.abs(x - a), db = Math.abs(x - b);
          // The inside moves both cuts, which is brightness; the edges alone change the contrast
          var edge = Math.min(8, (b - a) / 3);
          var kind = x > a + edge && x < b - edge ? 'both' : da < db || da === db && x < a ? 'low' : 'high';
          grip = {x: x, a: a, b: b, kind: kind};
        });

        var waiting = false;
        function later(action) {
          if (waiting) return;
          waiting = true;
          requestAnimationFrame(function () { waiting = false; action(); });
        }
        function short(v) { return v !== 0 && (Math.abs(v) < 0.01 || Math.abs(v) >= 1e6) ? v.toExponential(3) : String(+v.toPrecision(5)); }

        window.addEventListener('mousemove', function (event) {
          if (grip) {
            var d = chartX(event) - grip.x, a = grip.a, b = grip.b;
            if (grip.kind === 'both') d = Math.max(-a, Math.min(240 - b, d));
            if (grip.kind !== 'high') a = Math.max(0, grip.kind === 'low' ? Math.min(b - 1, a + d) : a + d);
            if (grip.kind !== 'low') b = Math.min(240, grip.kind === 'high' ? Math.max(a + 1, b + d) : b + d);
            cuts = [valueOf(a / 240 * histogram.top), valueOf(b / 240 * histogram.top)];
            selectCuts('');
            preset = null;
            setLocal(false);
            readout.textContent = 'cuts ' + short(cuts[0]) + ' – ' + short(cuts[1]);
            later(paint);
            return;
          }
          var p = position(event);
          if (start) {
            if (start.pan) {
              view[0] = Math.max(0, Math.min(W - view[2], start.view[0] - (p.x - start.x) * view[2]));
              view[1] = Math.max(0, Math.min(H - view[3], start.view[1] - (p.y - start.y) * view[3]));
              later(function () { show(); decorate(); });
            } else {
              start.end = p;
              decorate();
            }
            return;
          }
          if (p.x >= 0 && p.x < 1 && p.y >= 0 && p.y < 1 && frame.contains(event.target)) read(p);
        });
        window.addEventListener('mouseup', function () {
          grip = null;
          if (!start) return;
          var s = start;
          start = null;
          frame.style.cursor = pans ? 'grab' : '';
          if (!s.pan && s.end) {
            var r = selected(s);
            if (r[2] * frame.clientWidth > 5) {
              // Not closer than a few pixels
              var least = Math.min(1, Math.max(6 / view[2], 2 / view[3]));
              if (r[2] < least) r = [Math.min(r[0], 1 - least), Math.min(r[1], 1 - least), least, least];
              view = [view[0] + r[0] * view[2], view[1] + r[1] * view[3], r[2] * view[2], r[3] * view[3]];
              moved();
            }
          } else if (s.pan && local) {
            moved();
          }
          decorate();
        });

        // MARK: Zoom. Positions are in fractions of the frame

        function position(event) {
          var r = frame.getBoundingClientRect();
          return {x: (event.clientX - r.left) / r.width, y: (event.clientY - r.top) / r.height};
        }
        // From the corner where the drag began, with the proportions of the frame, and not leaving it
        function selected(s) {
          var dx = s.end.x - s.x, dy = s.end.y - s.y;
          var size = Math.min(Math.max(Math.abs(dx), Math.abs(dy)), dx < 0 ? s.x : 1 - s.x, dy < 0 ? s.y : 1 - s.y);
          return [dx < 0 ? s.x - size : s.x, dy < 0 ? s.y - size : s.y, size, size];
        }
        frame.addEventListener('mousedown', function (event) {
          if (event.button !== 0) return;
          event.preventDefault();
          var p = position(event);
          // Shift is for the other of the two. With all of the image in sight there is nowhere to move
          start = {x: p.x, y: p.y, pan: pans !== event.shiftKey && (pans || !isFull()), view: view.slice()};
          if (start.pan && pans) frame.style.cursor = 'grabbing';
        });
        frame.addEventListener('dblclick', function (event) {
          event.preventDefault();
          if (isFull()) return;
          view = full.slice();
          moved(); decorate();
        });

        // Pinching, which WebKit offers to the page first, and zooms all of it if nobody takes it
        var pinch = null;
        function onGesture(name, action) {
          frame.addEventListener(name, function (event) { event.preventDefault(); action(event); }, {passive: false});
        }
        onGesture('gesturestart', function (event) { start = null; pinch = {at: position(event), view: view.slice()}; });
        onGesture('gesturechange', function (event) {
          if (!pinch || !(event.scale > 0)) return;
          var from = pinch.view, p = pinch.at;
          // Not closer than a few pixels, as when dragging
          var size = Math.min(1, Math.max(from[2] / W / event.scale, Math.min(from[2] / W, Math.max(6 / W, 2 / H))));
          var w = size * W, h = size * H;
          // What was under the pointer stays there, unless at the edge
          view = size === 1 ? full.slice() : [Math.max(0, Math.min(W - w, from[0] + p.x * (from[2] - w))), Math.max(0, Math.min(H - h, from[1] + p.y * (from[3] - h))), w, h];
          later(function () { show(); decorate(); });
        });
        // Local cuts wait for the end, not to flicker
        onGesture('gestureend', function () {
          if (!pinch) return;
          pinch = null;
          moved(); decorate();
        });

        // Pixels of the file, counted from 1 and from the bottom, for a position in the frame
        function pixelAt(x, y) {
          return [(view[0] + x * view[2]) * bin + 0.5, (H - view[1] - y * view[3]) * bin + 0.5];
        }

        function read(p) {
          load();
          var col = Math.floor(view[0] + p.x * view[2]), row = H - 1 - Math.floor(view[1] + p.y * view[3]);
          if (col < 0 || col >= W || row < 0 || row >= H) return;
          var at = pixelAt(p.x, p.y), code = codes[(plane * H + row) * W + col], text = 'x ' + Math.round(at[0]) + '  y ' + Math.round(at[1]);
          if (data.axis) text += '  ' + axisValue(at[data.axis.vertical ? 1 : 0]).toFixed(2);
          if (data.sky) {
            var s = skyAt(data.sky, at[0], at[1]);
            if (s) text += '  ' + (data.sky.equatorial ? sexagesimal(s[0] / 15, 2) + ' ' + sexagesimal(s[1], 1, true) : s[0].toFixed(5) + ' ' + s[1].toFixed(5));
          }
          readout.textContent = text + '  = ' + (code === 65535 ? 'undefined' : data.coding[1] === 0 ? String(values[code]) : short(values[code])) + (bin > 1 ? ' (mean of ' + bin + '×' + bin + ')' : '');
        }

        // MARK: Axis and grids

        function axisValue(pixel) {
          var a = data.axis, d = (pixel - a.pixel) * a.step;
          return a.scale === 'log10' ? Math.pow(10, a.reference + d) : a.scale === 'ln' ? a.reference * Math.exp(d / a.reference) : a.reference + d;
        }
        function axisPixel(value) {
          var a = data.axis;
          return a.pixel + (a.scale === 'log10' ? Math.log10(value) - a.reference : a.scale === 'ln' ? a.reference * Math.log(value / a.reference) : value - a.reference) / a.step;
        }
        function redrawAxis() {
          var svg = box.querySelector('svg.axis');
          if (!svg || !data.axis) return;
          var p0 = pixelAt(0, 0)[0], p1 = pixelAt(1, 0)[0], v0 = axisValue(p0), v1 = axisValue(p1), out = '';
          ticks(Math.min(v0, v1), Math.max(v0, v1), 9).forEach(function (t) {
            var x = (axisPixel(t.value) - p0) / (p1 - p0) * 860;
            out += '<line class="tick" x1="' + x.toFixed(1) + '" x2="' + x.toFixed(1) + '" y1="0" y2="5"/>';
            if (x > 18 && x < 842) out += '<text x="' + x.toFixed(1) + '" y="17" text-anchor="middle">' + t.label + '</text>';
          });
          svg.innerHTML = out + '<text x="430" y="33" text-anchor="middle">' + escape(data.axis.label) + '</text>';
        }

        function decorate() {
          var w = frame.clientWidth, h = frame.clientHeight, out = '';
          overlay.setAttribute('viewBox', '0 0 ' + w + ' ' + h);
          if (pixelGrid) {
            var p0 = pixelAt(0, 1), p1 = pixelAt(1, 0);
            ticks(p0[0], p1[0], Math.max(2, w / 110)).forEach(function (t) {
              var x = ((t.value - p0[0]) / (p1[0] - p0[0]) * w).toFixed(1);
              out += '<line x1="' + x + '" x2="' + x + '" y1="0" y2="' + h + '"/><text x="' + (+x + 3) + '" y="' + (h - 4) + '">' + t.label + '</text>';
            });
            ticks(p0[1], p1[1], Math.max(2, h / 90)).forEach(function (t) {
              var y = ((p1[1] - t.value) / (p1[1] - p0[1]) * h).toFixed(1);
              out += '<line x1="0" x2="' + w + '" y1="' + y + '" y2="' + y + '"/><text x="3" y="' + (+y - 3) + '">' + t.label + '</text>';
            });
          }
          if (lines) out += drawLines(w, h);
          if (skyGrid) out += drawSky(w, h);
          if (compass) out += drawCompass(w, h);
          if (start && start.end && !start.pan) {
            var r = selected(start);
            out += '<rect x="' + r[0] * w + '" y="' + r[1] * h + '" width="' + r[2] * w + '" height="' + r[3] * h + '"/>';
          }
          overlay.innerHTML = out;
          redrawAxis();
        }

        // Spectral lines across the spectrum
        function drawLines(w, h) {
          var vertical = data.axis.vertical, k = vertical ? 1 : 0, size = vertical ? h : w;
          var first = pixelAt(0, 1)[k], last = pixelAt(1, 0)[k], paths = {'': '', dim: ''}, all = '', labels = '';
          lines.marks(function (value) {
            var t = (axisPixel(value) - first) / (last - first);
            return t >= 0 && t <= 1 ? (vertical ? 1 - t : t) * size : null;
          }).forEach(function (line) {
            var p = line.x.toFixed(1), c = line.sky ? 'dim' : '', d = vertical ? 'M0 ' + p + 'H' + w : 'M' + p + ' 0V' + h;
            paths[c] += d; all += d;
            if (line.labelled) labels += '<text class="' + c + '" ' + (vertical ? 'x="3" y="' + (line.x - 3).toFixed(1) + '"'
              : 'transform="translate(' + (line.x - 3).toFixed(1) + ' 4) rotate(-90)" text-anchor="end"') + '>' + line.name + '</text>';
          });
          if (!all) return '';
          return '<g class="lines"><path class="halo" d="' + all + '"/><path d="' + paths[''] + '"/><path class="dim" d="' + paths.dim + '"/>' + labels + '</g>';
        }

        // Arrows to the north and the east in the corner, for the middle of what is in sight
        function drawCompass(w, h) {
          if (w < 90 || h < 90) return '';
          var at = [[0, 0], [1, 0], [0, 1]].map(function (d) { var p = pixelAt(0.5 + d[0] / w, 0.5 + d[1] / h); return skyAt(data.sky, p[0], p[1]); });
          if (!at[0] || !at[1] || !at[2]) return '';
          // How far to the east and to the north one goes by a step to the right, and by one down
          var steps = at.slice(1).map(function (s) { return [(((s[0] - at[0][0] + 540) % 360) - 180) * Math.cos(at[0][1] * RAD), s[1] - at[0][1]]; });
          var a = steps[0][0], b = steps[1][0], c = steps[0][1], d = steps[1][1], det = a * d - b * c;
          var tips = [[-b / det, a / det], [d / det, -c / det]].map(function (v) { var r = Math.hypot(v[0], v[1]); return [v[0] / r, v[1] / r]; });
          if (!tips.every(function (v) { return isFinite(v[0]) && isFinite(v[1]); })) return '';
          var length = 36, reach = length + 16;
          var x = 12 - Math.min(0, tips[0][0] * reach, tips[1][0] * reach), y = 12 - Math.min(0, tips[0][1] * reach, tips[1][1] * reach);
          var path = '', letters = '';
          tips.forEach(function (v, i) {
            var ex = x + v[0] * length, ey = y + v[1] * length, angle = Math.atan2(v[1], v[0]);
            path += 'M' + x.toFixed(1) + ' ' + y.toFixed(1) + 'L' + ex.toFixed(1) + ' ' + ey.toFixed(1);
            [-0.4, 0.4].forEach(function (side) { path += 'M' + ex.toFixed(1) + ' ' + ey.toFixed(1) + 'L' + (ex - 8 * Math.cos(angle + side)).toFixed(1) + ' ' + (ey - 8 * Math.sin(angle + side)).toFixed(1); });
            letters += '<text x="' + (x + v[0] * (length + 9)).toFixed(1) + '" y="' + (y + v[1] * (length + 9) + 4).toFixed(1) + '">' + 'NE'[i] + '</text>';
          });
          return '<g class="sky compass"><path class="halo" d="' + path + '"/><path d="' + path + '"/>' + letters + '</g>';
        }

        // Lines of equal coordinates, found by crossing the cells of a mesh
        function drawSky(w, h) {
          var N = 40, mesh = [[], []], i, j, middle = skyAt(data.sky, pixelAt(0.5, 0.5)[0], pixelAt(0.5, 0.5)[1]);
          if (!middle) return '';
          for (j = 0; j <= N; j++) for (i = 0; i <= N; i++) {
            var at = pixelAt(i / N, j / N), s = skyAt(data.sky, at[0], at[1]);
            // Around the middle, for the longitude not to jump at zero
            mesh[0].push(s ? ((s[0] - middle[0] + 540) % 360) - 180 : NaN);
            mesh[1].push(s ? s[1] : NaN);
          }
          var out = '';
          mesh.forEach(function (values, axis) {
            var good = values.filter(isFinite), low = Math.min.apply(null, good), high = Math.max.apply(null, good);
            var hours = axis === 0 && data.sky.equatorial, unit = hours ? 15 : 1, offset = axis === 0 ? middle[0] : 0;
            var steps = [90, 45, 30, 15, 10, 5, 2, 1, 1/2, 1/3, 1/6, 1/12, 1/30, 1/60, 1/120, 1/180, 1/360, 1/720, 1/1800, 1/3600, 1/7200, 1/18000, 1/36000];
            if (hours) steps[0] = 6, steps[1] = 4, steps[2] = 3, steps[3] = 2, steps[4] = steps[5] = steps[6] = 1;
            var step = steps[0] * unit;
            steps.forEach(function (s) { if ((high - low) / (s * unit) <= 7) step = s * unit; });
            for (var k = Math.ceil((low + offset) / step); k <= Math.floor((high + offset) / step); k++) {
              var level = k * step - offset, path = '', label = null;
              for (j = 0; j < N; j++) for (i = 0; i < N; i++) {
                var q = j * (N + 1) + i, corners = [[i, j, values[q]], [i + 1, j, values[q + 1]], [i + 1, j + 1, values[q + N + 2]], [i, j + 1, values[q + N + 1]]], cross = [];
                for (var c = 0; c < 4; c++) {
                  var a = corners[c], b = corners[(c + 1) % 4];
                  if (!(Math.abs(a[2] - b[2]) < 90) || (a[2] < level) === (b[2] < level)) continue;
                  var t = (level - a[2]) / (b[2] - a[2]);
                  cross.push([(a[0] + t * (b[0] - a[0])) / N * w, (a[1] + t * (b[1] - a[1])) / N * h]);
                }
                if (cross.length !== 2) continue;
                path += 'M' + cross[0][0].toFixed(1) + ' ' + cross[0][1].toFixed(1) + 'L' + cross[1][0].toFixed(1) + ' ' + cross[1][1].toFixed(1);
                cross.forEach(function (p) {
                  // Longitudes are written at the bottom, latitudes on the left
                  if (!label || (axis === 0 ? p[1] > label[1] : p[0] < label[0])) label = p;
                });
              }
              if (!path) continue;
              out += '<path d="' + path + '"/>';
              var value = (k * step) / unit, text;
              if (axis === 0) value = ((value % (360 / unit)) + 360 / unit) % (360 / unit);
              if (data.sky.equatorial) text = sexagesimal(value, step / unit < 1 / 3601 ? 1 : 0, axis === 1);
              else text = value.toFixed(step < 0.001 ? 4 : step < 0.1 ? 3 : step < 1 ? 2 : 0) + '°';
              var lx = Math.max(3, Math.min(w - 60, label[0] + 3)), ly = Math.max(12, Math.min(h - 4, label[1] - 3));
              out += '<text class="sky" x="' + lx.toFixed(1) + '" y="' + ly.toFixed(1) + '">' + text + '</text>';
            }
          });
          return '<g class="sky">' + out + '</g>';
        }

        window.addEventListener('resize', function () { if (canvas) show(); if (pixelGrid || skyGrid || compass || lines) decorate(); });
        if (pixelGrid || skyGrid || compass) decorate();
        // After the page is on the screen, not to delay it
        requestAnimationFrame(function () { setTimeout(function () { if (!histogram) drawHistogram(); }); });
      }

      document.querySelectorAll('.image').forEach(function (box) {
        try { setupImage(box); } catch (error) { console.error(error); }
      });
    """#
}
