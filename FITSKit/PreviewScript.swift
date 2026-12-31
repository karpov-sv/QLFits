extension PreviewPage {
    /// Cursor readout, zoom, grid and line markers for the graphs, and what `imageScript` does for images.
    static let script = #"""
    (function () {
      'use strict';
      // Air wavelengths in Angstroms, vacuum ones below 2000
      var LINES = {
        'H': [['Lyα',1215.67],['H8',3889.05],['Hε',3970.07],['Hδ',4101.73],['Hγ',4340.46],['Hβ',4861.32],['Hα',6562.79],
              ['Pa12',8750.47],['Pa11',8862.78],['Pa10',9014.91],['Pa9',9229.01],['Paε',9545.97],['Paδ',10049.37],['Paγ',10938.09],['Paβ',12818.08],
              ['Br12',16407.2],['Br11',16806.5],['Br10',17362.1],['Brγ',21655.3]],
        'He': [['He II',1640.42],['He I',3888.65],['He I',4026.19],['He II',4199.83],['He I',4471.48],['He II',4541.59],['He II',4685.68],
               ['He I',4921.93],['He I',5015.68],['He II',5411.52],['He I',5875.62],['He I',6678.15],['He I',7065.19],['He I',7281.35],
               ['He II',10123.6],['He I',10830.3],['He I',20581.3]],
        'Metals': [['N V',1238.82],['Si IV',1393.76],['C IV',1548.19],['Mg II',2795.53],['Ca K',3933.66],['Ca H',3968.47],['Ca I',4226.73],
                   ['N III',4640.64],['C III',4647.42],['Mg b',5167.32],['Mg b',5172.68],['Mg b',5183.60],['Fe II',5018.44],['Fe II',5169.03],
                   ['C III',5695.92],['C IV',5801.33],['C IV',5811.98],['Na D',5889.95],['Na D',5895.92],['Si II',6347.11],['Si II',6371.37],['Li I',6707.8],
                   ['O I',7771.94],['O I',8446.36],['Ca II',8498.02],['Ca II',8542.09],['Ca II',8662.14]],
        'Nebular': [['C III]',1908.73],['[O II]',3726.03],['[O II]',3728.82],['[Ne III]',3868.76],['[O III]',4363.21],['[O III]',4958.91],['[O III]',5006.84],
                    ['[N II]',5754.59],['[O I]',6300.30],['[O I]',6363.78],['[N II]',6548.05],['[N II]',6583.45],['[S II]',6716.44],['[S II]',6730.82],
                    ['[Ar III]',7135.79],['[S III]',9068.6],['[S III]',9530.6],['[Fe II]',12566.8],['[Fe II]',16435.5]],
        'Sky': [['Hg',4358.34],['Hg',5460.74],['O I',5577.34],['Na',5889.95],['O I',6300.30],['O I',6363.78],['O₂ B',6869],['H₂O',7186],['O₂ A',7605],['H₂O',8227],['H₂O',9350]]
      };
      var UNITS = {'Å': 1, 'nm': 0.1, 'µm': 1e-4, 'm': 1e-10};

      // Morton (2000), as used by VALD
      function toVacuum(air) {
        if (air < 2000) return air;
        var s = 1e8 / (air * air);
        return air * (1 + 0.00008336624212083 + 0.02408926869968 / (130.1065924522 - s) + 0.0001599740894897 / (38.92568793293 - s));
      }
      function escape(text) { return text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;'); }
      function superscript(n) { return String(n).replace(/[-0-9]/g, function (c) { return c === '-' ? '⁻' : '⁰¹²³⁴⁵⁶⁷⁸⁹'[c]; }); }

      // The same choice of ticks as in the picture made beforehand
      function ticks(low, high, count) {
        var raw = (high - low) / count;
        if (!(raw > 0)) return [];
        var power = Math.pow(10, Math.floor(Math.log10(raw)));
        var step = [1, 2, 5, 10].map(function (m) { return m * power; }).find(function (s) { return s >= raw * 0.999; }) || raw;
        var digits = Math.min(12, Math.max(0, -Math.floor(Math.log10(step) + 1e-9))), result = [];
        for (var i = Math.ceil(low / step); i <= Math.floor(high / step) && result.length < 100; i++)
          result.push({value: i * step, label: (i * step).toFixed(digits)});
        return result;
      }

    \#(datesScript)

      // Buttons to choose one of a few things. Returns a function to show another one as chosen
      function choice(bar, title, names, current, action) {
        var label = document.createElement('span');
        label.textContent = title;
        bar.appendChild(label);
        var all = names.map(function (pair) {
          var b = document.createElement('button');
          b.value = pair[0]; b.textContent = pair[1];
          b.addEventListener('click', function () { action(pair[0]); select(pair[0]); });
          bar.appendChild(b);
          return b;
        });
        function select(name) { all.forEach(function (b) { b.classList.toggle('on', b.value === name); }); }
        select(current);
        return select;
      }

      // What dragging over an image or a graph does
      function dragChoice(bar, current, element, changed) {
        function choose(name) { changed(name === 'pan'); element.style.cursor = name === 'pan' ? 'grab' : ''; }
        choice(bar, 'Drag:', [['zoom', 'Zoom'], ['pan', 'Pan']], current, choose);
        choose(current);
      }

      // Buttons for the groups of spectral lines, added to a bar, and another bar to shift them.
      // One pixel is given as a part of the wavelength, and `changed` is called when the lines are to be drawn anew
      function lineControls(bar, unit, vacuum, pixel, changed) {
        var shown = {}, shift = 0;
        var label = document.createElement('span');
        label.textContent = 'Lines:';
        bar.appendChild(label);
        function button(text, action) {
          var b = document.createElement('button');
          b.textContent = text; b.title = title;
          b.addEventListener('click', action);
          bar.appendChild(b);
          return b;
        }
        var names = Object.keys(LINES), title = 'Laboratory wavelengths in ' + (vacuum ? 'vacuum' : 'air'), groups = [];
        var isAll = function () { return names.every(function (name) { return shown[name]; }); };
        var choose = function (chosen, on) {
          chosen.forEach(function (name) { shown[name] = on; });
          groups.forEach(function (b, i) { b.classList.toggle('on', !!shown[names[i]]); });
          all.classList.toggle('on', isAll());
          shifter.hidden = !names.some(function (name) { return name !== 'Sky' && shown[name]; });
          changed();
        };
        var all = button('All', function () { choose(names, !isAll()); });
        names.forEach(function (name) { groups.push(button(name, function () { choose([name], !shown[name]); })); });

        // Moves the lines of the object, by a velocity or by a redshift
        var shifter = document.createElement('div'), slider = document.createElement('input'), amount = document.createElement('span');
        var asRedshift = false, C = 299792.458;
        shifter.className = 'bar';
        amount.className = 'amount';
        shifter.hidden = true;
        slider.type = 'range';
        function setShift(z) {
          shift = Math.max(asRedshift ? 0 : -3000 / C, Math.min(asRedshift ? 7 : 3000 / C, z));
          slider.value = asRedshift ? Math.sqrt(shift) : shift * C;
          amount.textContent = asRedshift ? 'z = ' + shift.toFixed(4) : (shift < 0 ? '−' : '+') + Math.abs(Math.round(shift * C)) + ' km/s';
          changed();
        }
        function setMode(redshift) {
          asRedshift = redshift;
          // The square root makes room for small redshifts
          slider.min = redshift ? 0 : -3000; slider.max = redshift ? Math.sqrt(7) : 3000; slider.step = redshift ? 0.0005 : 1;
          velocity.classList.toggle('on', !redshift); redshifts.classList.toggle('on', redshift);
          setShift(shift);
        }
        function small(text, action, title) {
          var b = document.createElement('button');
          b.textContent = text; b.title = title;
          b.addEventListener('click', action);
          shifter.appendChild(b);
          return b;
        }
        // One pixel of the picture as it is now: the closer the look, the finer the step
        function nudge(sign) { setShift(shift + sign * pixel()); }
        var velocity = small('Velocity', function () { setMode(false); }, 'Shift the lines by up to 3000 km/s');
        var redshifts = small('Redshift', function () { setMode(true); }, 'Shift the lines up to z = 7');
        small('−', function () { nudge(-1); }, 'By one pixel');
        shifter.appendChild(slider);
        small('+', function () { nudge(1); }, 'By one pixel');
        small('0', function () { setShift(0); }, 'Laboratory wavelengths');
        shifter.appendChild(amount);
        slider.addEventListener('input', function () { setShift(asRedshift ? slider.value * slider.value : slider.value / C); });
        setMode(false);
        return {
          shifter: shifter,
          // Those to draw, in order. The function gives the place of a wavelength, or null if it is out of sight
          marks: function (place) {
            var found = [], last = -100;
            names.forEach(function (name) {
              if (shown[name]) LINES[name].forEach(function (line) {
                var x = place((vacuum ? toVacuum(line[1]) : line[1]) * UNITS[unit] * (name === 'Sky' ? 1 : 1 + shift));
                if (x !== null) found.push({x: x, name: line[0], sky: name === 'Sky'});
              });
            });
            found.sort(function (a, b) { return a.x - b.x; });
            // Labels that would overlap wait for a closer look
            found.forEach(function (line) { line.labelled = line.x - last >= 12; if (line.labelled) last = line.x; });
            return found;
          }
        };
      }

      function setup(box) {
        var data = JSON.parse(box.querySelector('script').textContent), svg = box.querySelector('svg');
        if (!data || !svg) return;
        var fx = data.frame[0], fy = data.frame[1], fw = data.frame[2], fh = data.frame[3];
        var picture = svg.querySelector('.drawing').innerHTML, drawing = svg.querySelector('.drawing'), overlay = svg.querySelector('.overlay');
        var view = data.range.slice(), start = null, lines = null, pans = false, isBox = false;

        var bar = document.createElement('div');
        bar.className = 'bar';
        function button(text, action, title) {
          var b = document.createElement('button');
          b.textContent = text;
          if (title) b.title = title;
          b.addEventListener('click', function () { action(b); });
          bar.appendChild(b);
          return b;
        }
        button('Grid', function (b) { b.classList.toggle('on'); svg.classList.toggle('nogrid'); }).classList.add('on');
        // The times as dates: of the ticks and of the readout, and the rest stays as it is
        var xLabel = svg.querySelector('.xlabel'), xName = xLabel.textContent, calendar = data.dates && dateAxis(data.dates.zero, data.dates.unit), dates = null;
        if (calendar) {
          var toggle = function (b) { dates = dates ? null : calendar; b.classList.toggle('on', !!dates); };
          var datesButton = button('Dates', function (b) { toggle(b); zoom(view); }, 'Dates of the calendar, with the times as in the file, not converted to UTC');
          if (data.showsDates) toggle(datesButton);
        }
        if (data.unit && UNITS[data.unit]) {
          lines = lineControls(bar, data.unit, data.vacuum, function () { return (view[1] - view[0]) / fw / ((view[0] + view[1]) / 2); }, function () { mark(); });
        }
        dragChoice(bar, data.drag, svg, function (on) { pans = on; });
        var reset = button('Reset zoom', function () { zoom(data.range.slice()); });
        reset.hidden = true;
        var readout = document.createElement('span');
        readout.className = 'readout';
        readout.textContent = pans ? 'drag to move, pinch to zoom' : 'drag or pinch to zoom';
        bar.appendChild(readout);
        box.insertBefore(bar, svg);
        if (lines) box.insertBefore(lines.shifter, svg);

        function px(x) { return fx + (x - view[0]) / (view[1] - view[0]) * fw; }
        function py(y) {
          var t = (y - view[2]) / (view[3] - view[2]);
          t = Math.max(-0.1, Math.min(1.1, t));
          return data.inverted ? fy + t * fh : fy + fh - t * fh;
        }
        function xAt(p) { return view[0] + (p - fx) / fw * (view[1] - view[0]); }
        function yAt(p) { var t = (p - fy) / fh; return view[2] + (data.inverted ? t : 1 - t) * (view[3] - view[2]); }
        function inside(x) { return x >= view[0] && x <= view[1]; }

        function zoom(range) {
          view = range;
          var full = view.every(function (v, i) { return v === data.range[i]; });
          reset.hidden = full;
          if (full) isBox = false;
          if (full && !dates) { drawing.innerHTML = picture; xLabel.textContent = xName; }
          else drawing.innerHTML = draw();
          mark();
        }

        function draw() {
          var out = '', top = Math.max(Math.abs(view[2]), Math.abs(view[3]));
          var power = top > 0 ? Math.floor(Math.log10(top)) : 0;
          if (power >= -2 && power <= 4) power = 0;
          var scale = Math.pow(10, power);
          var days = dates && dates.ticks(view[0], view[1], 8), width = svg.viewBox.baseVal.width;
          xLabel.textContent = days ? (days.day || 'Date') + ' (' + xName + ')' : xName;
          (days ? days.ticks : ticks(view[0], view[1], 9)).forEach(function (t) {
            var p = px(t.value).toFixed(1), at = days ? Math.min(p, width - 34) : p;
            out += '<line class="grid" x1="' + p + '" x2="' + p + '" y1="' + fy + '" y2="' + (fy + fh) + '"/><text x="' + at + '" y="' + (fy + fh + 16) + '" text-anchor="middle">' + t.label + '</text>';
          });
          ticks(view[2] / scale, view[3] / scale, 6).forEach(function (t) {
            var p = py(t.value * scale);
            out += '<line class="grid" x1="' + fx + '" x2="' + (fx + fw) + '" y1="' + p.toFixed(1) + '" y2="' + p.toFixed(1) + '"/><text x="' + (fx - 6) + '" y="' + (p + 4).toFixed(1) + '" text-anchor="end">' + t.label + '</text>';
          });
          out += '<text transform="translate(14 ' + (fy + fh / 2) + ') rotate(-90)" text-anchor="middle">' + escape(data.yLabel + (power ? ' × 10' + superscript(power) : '')) + '</text>';
          var curves = '', bands = '';
          data.series.forEach(function (s, index) {
            if (data.style === 'points' || s.flagged) {
              var d = '', shape = data.shapes[s.mark] || {dx: 0, dy: 0, path: 'h0'};
              for (var i = 0; i < s.x.length; i++) if (inside(s.x[i])) d += 'M' + (px(s.x[i]) + shape.dx).toFixed(1) + ' ' + (py(s.y[i]) + shape.dy).toFixed(1) + shape.path;
              curves += '<path class="' + (data.shapes[s.mark] ? 'marks' : 'dots') + (s.mark ? ' ' + s.mark : '') + (s.flagged ? ' flagged' : s.colour === undefined ? '' : ' b' + s.colour) + '" d="' + d + '"/>';
              return;
            }
            var points = [], upper = [], lower = [], i = 0, n = s.x.length;
            // Ends a piece of the curve, where there are undefined points
            function finish() {
              // A point between two gaps is a line of no length, seen as a dot
              if (points.length === 1) points.push(points[0]);
              if (points.length) curves += '<polyline class="line' + index % 2 + '" points="' + points.join(' ') + '"/>';
              if (upper.length > 1) bands += '<polygon class="band" points="' + upper.concat(lower.reverse()).join(' ') + '"/>';
              points = []; upper = []; lower = [];
            }
            while (i < n) {
              if (s.y[i] === null) { finish(); i++; continue; }
              // Points just outside are needed to draw the curve up to the edge
              if (!inside(s.x[i]) && !(i > 0 && inside(s.x[i - 1])) && !(i + 1 < n && inside(s.x[i + 1]))) { i++; continue; }
              var bin = Math.floor(px(s.x[i])), low = i, high = i, first = i, last = i, count = 0, sum = 0, errors = 0, known = 0;
              do {
                if (s.y[i] === null) { i++; continue; }
                last = i; count++;
                if (s.y[i] < s.y[low]) low = i;
                if (s.y[i] > s.y[high]) high = i;
                sum += s.y[i];
                if (s.e && s.e[i] !== null) { errors += s.e[i]; known++; }
                i++;
              } while (i < n && Math.floor(px(s.x[i])) === bin);
              [first, low, high, last].sort(function (a, b) { return a - b; }).forEach(function (k, j, all) {
                if (j && all[j - 1] === k) return;
                var y = py(s.y[k]).toFixed(1), x = px(s.x[k]).toFixed(1);
                if (data.style === 'steps' && points.length) points.push(x + ',' + points[points.length - 1].split(',')[1]);
                points.push(x + ',' + y);
              });
              if (known) {
                var x = ((px(s.x[first]) + px(s.x[last])) / 2).toFixed(1), mean = sum / count;
                upper.push(x + ',' + py(mean + errors / known).toFixed(1));
                lower.push(x + ',' + py(mean - errors / known).toFixed(1));
              }
              if (last < i - 1) finish();
            }
            finish();
          });
          return out + '<g clip-path="url(#c)">' + bands + curves + '</g>';
        }

        function mark() {
          if (!lines) return;
          var out = '';
          lines.marks(function (x) { return inside(x) ? px(x) : null; }).forEach(function (line) {
            var p = line.x.toFixed(1), c = line.sky ? ' sky' : '';
            out += '<line class="marker' + c + '" x1="' + p + '" x2="' + p + '" y1="' + fy + '" y2="' + (fy + fh) + '"/>';
            if (line.labelled) out += '<text class="marker' + c + '" transform="translate(' + (line.x - 3).toFixed(1) + ' ' + (fy + 4) + ') rotate(-90)" text-anchor="end">' + line.name + '</text>';
          });
          overlay.querySelector('.markers').innerHTML = out;
        }

        function position(event) {
          var r = svg.getBoundingClientRect(), k = svg.viewBox.baseVal.width / r.width;
          return {x: (event.clientX - r.left) * k, y: (event.clientY - r.top) * k};
        }
        function within(p) { return p.x >= fx && p.x <= fx + fw && p.y >= fy && p.y <= fy + fh; }
        var cursor = overlay.querySelector('.cursor'), dot = overlay.querySelector('.dot'), selection = overlay.querySelector('.selection');
        function show(element, visible) { element.style.display = visible ? 'inline' : 'none'; }

        function read(p) {
          var best = Infinity, x, y, band, mark, MARKS = {limit: 'limit', forced: 'forced', current: 'this alert'};
          data.series.forEach(function (s) {
            if (s.flagged) return;
            for (var i = 0; i < s.x.length; i++) {
              if (s.y[i] === null || !inside(s.x[i])) continue;
              var dx = px(s.x[i]) - p.x;
              if (dx > 30 || dx < -30) continue;
              // Along a curve what matters is the position along the axis
              var dy = (py(s.y[i]) - p.y) * (data.style === 'points' ? 1 : data.series.length > 1 ? 0.05 : 0), d = dx * dx + dy * dy;
              // Of those at the same place, the one drawn over the others
              if (d <= best) { best = d; x = s.x[i]; y = s.y[i]; band = s.band; mark = MARKS[s.mark]; }
            }
          });
          var found = best < Infinity;
          show(cursor, found); show(dot, found);
          if (!found) { readout.textContent = ''; return; }
          cursor.setAttribute('x1', px(x)); cursor.setAttribute('x2', px(x));
          dot.setAttribute('cx', px(x)); dot.setAttribute('cy', Math.max(fy, Math.min(fy + fh, py(y))));
          var digits = Math.max(0, Math.min(8, 3 - Math.floor(Math.log10(view[1] - view[0]))));
          readout.textContent = (band ? band + '   ' : '') + (mark ? mark + '   ' : '') + (dates ? dates.text(x) + '   ' : '') + x.toFixed(Math.max(digits, 1)) + (data.unit ? ' ' + data.unit : '') + '   ' + (y !== 0 && (Math.abs(y) < 0.01 || Math.abs(y) >= 1e5) ? y.toExponential(4) : String(+y.toPrecision(7)));
        }

        svg.addEventListener('mousedown', function (event) {
          var p = position(event);
          if (event.button !== 0 || !within(p)) return;
          // Shift is for the other of the two
          start = {x: p.x, y: p.y, pan: pans !== event.shiftKey, view: view.slice()};
          if (start.pan) svg.style.cursor = 'grabbing';
          event.preventDefault();
        });
        window.addEventListener('mousemove', function (event) {
          var p = position(event);
          if (!start) {
            if (within(p) && svg.contains(event.target)) read(p);
            else { show(cursor, false); show(dot, false); }
            return;
          }
          show(cursor, false); show(dot, false);
          if (start.pan) { pan(p); return; }
          var r = area(p);
          show(selection, true);
          selection.setAttribute('x', r.x0); selection.setAttribute('width', r.x1 - r.x0);
          selection.setAttribute('y', r.y0); selection.setAttribute('height', r.y1 - r.y0);
          var name = dates ? dates.text : function (x) { return x.toPrecision(6); };
          readout.textContent = name(xAt(r.x0)) + ' – ' + name(xAt(r.x1));
        });
        // A mostly horizontal drag selects the range in x alone
        function area(p) {
          var x = Math.max(fx, Math.min(fx + fw, p.x)), y = Math.max(fy, Math.min(fy + fh, p.y));
          var flat = Math.abs(y - start.y) < 25;
          return {x0: Math.min(x, start.x), x1: Math.max(x, start.x), y0: flat ? fy : Math.min(y, start.y), y1: flat ? fy + fh : Math.max(y, start.y), flat: flat};
        }
        window.addEventListener('mouseup', function (event) {
          if (!start) return;
          var isPan = start.pan, r = area(position(event));
          start = null;
          svg.style.cursor = pans ? 'grab' : '';
          show(selection, false);
          if (isPan || r.x1 - r.x0 < 4) return;
          var x0 = xAt(r.x0), x1 = xAt(r.x1), range = heights(x0, x1);
          if (!range) { readout.textContent = 'no more detail there'; return; }
          isBox = !r.flat;
          if (isBox) {
            var a = yAt(r.y0), b = yAt(r.y1);
            range = [Math.min(a, b), Math.max(a, b)];
          }
          zoom([x0, x1, range[0], range[1]]);
        });

        // The range of the values between two places, or null if there are too few of them
        function heights(x0, x1) {
          var low = Infinity, high = -Infinity, count = 0;
          data.series.forEach(function (s) {
            if (s.flagged) return;
            for (var i = 0; i < s.x.length; i++) if (s.y[i] !== null && s.x[i] >= x0 && s.x[i] <= x1) {
              count++; low = Math.min(low, s.y[i]); high = Math.max(high, s.y[i]);
            }
          });
          if (count < 3) return null;
          var margin = (high - low) * 0.05 || Math.abs(high) * 0.1 || 1;
          return [low - margin, high + margin];
        }

        // Drawing as often as the screen can show it
        var next = null;
        function later(range) {
          if (!next) requestAnimationFrame(function () { var range = next; next = null; if (range) zoom(range); });
          next = range;
        }
        function clamp(value, low, high) { return Math.max(low, Math.min(high, value)); }

        // Along the axis up to its ends, and also up and down if the drag goes clearly there
        function pan(p) {
          var from = start.view, all = data.range, w = from[1] - from[0], h = from[3] - from[2];
          if (from.join() === all.join()) return;
          var x = clamp(from[0] - (p.x - start.x) / fw * w, all[0], all[1] - w), dy = p.y - start.y;
          dy = Math.sign(dy) * Math.max(0, Math.abs(dy) - 25);
          if (dy) isBox = true;
          // The middle stays where there may be something
          var middle = clamp((from[2] + from[3]) / 2 + (data.inverted ? -dy : dy) / fh * h, Math.min(all[2], from[2]), Math.max(all[3], from[3]));
          later([x, x + w, dy ? middle - h / 2 : from[2], dy ? middle + h / 2 : from[3]]);
        }

        // Pinching, which WebKit offers to the page first. It is along the axis, and the height follows the points in sight,
        // unless it was chosen by hand
        var pinch = null;
        function onGesture(name, action) {
          svg.addEventListener(name, function (event) { event.preventDefault(); action(event); }, {passive: false});
        }
        onGesture('gesturestart', function (event) {
          start = null;
          show(selection, false); show(cursor, false); show(dot, false);
          pinch = {at: clamp((position(event).x - fx) / fw, 0, 1), view: view.slice()};
        });
        onGesture('gesturechange', function (event) {
          if (!pinch || !(event.scale > 0)) return;
          var from = pinch.view, all = data.range, w = (from[1] - from[0]) / event.scale;
          if (w >= all[1] - all[0]) { later(all.slice()); return; }
          var x = clamp(from[0] + pinch.at * (from[1] - from[0] - w), all[0], all[1] - w), range = heights(x, x + w);
          if (!range) return;
          if (isBox) range = [from[2], from[3]];
          else {
            // Spikes left out of the whole graph are not to spoil its parts either, unless they are all there is
            var low = Math.max(range[0], Math.min(all[2], from[2])), high = Math.min(range[1], Math.max(all[3], from[3]));
            if (low < high) range = [low, high];
          }
          later([x, x + w, range[0], range[1]]);
        });
        onGesture('gestureend', function () { pinch = null; });
        svg.addEventListener('dblclick', function (event) { event.preventDefault(); zoom(data.range.slice()); });
        if (dates) zoom(view);
      }

      document.querySelectorAll('.tables').forEach(function (box) {
        var bar = document.createElement('div'), columns = box.querySelector('.columns'), rows = box.querySelector('.rows');
        bar.className = 'bar';
        choice(bar, 'Show:', [['columns', 'By column'], ['rows', 'By row']], rows.hidden ? 'columns' : 'rows', function (name) {
          columns.hidden = name === 'rows';
          rows.hidden = !columns.hidden;
        });
        box.insertBefore(bar, box.firstChild);
      });

      document.querySelectorAll('.graph').forEach(function (box) {
        // A failure leaves the picture as it is
        try { setup(box); } catch (error) { console.error(error); }
      });

    \#(imageScript)
    })();
    """#
}
