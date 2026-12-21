;;; markdown-modern-jit-test.el --- Tests for jit-lock rendering and reveal -*- lexical-binding: t; no-byte-compile: t; -*-

;; This file is part of markdown-modern.

;;; Commentary:

;; Tests for the jit-lock fontify entry point, block-level region extension,
;; reveal-at-point element detection, the reveal guard, and the mermaid image
;; cache. Both Markdown grammars are required.

;;; Code:

(require 'ert)
(require 'markdown-modern)

(defmacro markdown-modern-jit-test--with-buffer (text &rest body)
  "Insert TEXT in a temp buffer with Markdown parsers and run BODY."
  (declare (indent 1))
  `(with-temp-buffer
     (setq-local markdown-modern--rendering-enabled t)
     (markdown-modern-render--init)
     (insert ,text)
     (markdown-modern-ts--init)
     (goto-char (point-min))
     ,@body))

(defun markdown-modern-jit-test--markdown-modern-overlays (start end)
  "Return markdown-modern overlays overlapping START..END."
  (seq-filter (lambda (ov) (overlay-get ov 'markdown-modern))
              (overlays-in start end)))

;;; jit-lock fontify entry

(ert-deftest jit/fontify-returns-bounds-and-renders ()
  "`markdown-modern--jit-fontify' renders overlays and returns a jit-lock-bounds cons."
  (markdown-modern-jit-test--with-buffer "# Heading\n\nSome **bold** text.\n"
    (let ((result (markdown-modern--jit-fontify (point-min) (point-max))))
      (should (eq (car result) 'jit-lock-bounds))
      (should (integerp (cadr result)))
      (should (integerp (cddr result)))
      (should (> (length (markdown-modern-jit-test--markdown-modern-overlays
                          (point-min) (point-max)))
                 0)))))

(ert-deftest jit/fontify-disabled-renders-nothing ()
  "With rendering disabled the fontify function does no work."
  (markdown-modern-jit-test--with-buffer "# Heading\n"
    (setq-local markdown-modern--rendering-enabled nil)
    (should-not (markdown-modern--jit-fontify (point-min) (point-max)))
    (should (= 0 (length (markdown-modern-jit-test--markdown-modern-overlays
                          (point-min) (point-max)))))))

(ert-deftest jit/reparse-re-renders-distant-blocks ()
  "A change in how distant text parses renders that text again.
An empty table row parses as a delimiter row, so the next table becomes part
of another one.  Typing in the row fixes the parse, and the next table must
then be drawn again."
  (with-temp-buffer
    (insert "| a | b |\n|---|---|\n| 1 | 2 |\n\ntext\n\n| c | d |\n|---|---|\n| 3 | 4 |\n")
    (markdown-modern-mode)
    (cl-flet ((second-table-drawn-p ()
                (jit-lock-fontify-now)
                (save-excursion
                  (goto-char (point-min))
                  (search-forward "| c")
                  (markdown-modern-jit-test--markdown-modern-overlays
                   (line-beginning-position) (line-end-position)))))
      (should (second-table-drawn-p))
      (goto-char (point-min))
      (search-forward "| 2")
      (markdown-modern-table-next-cell)
      (second-table-drawn-p)
      (insert "z")
      (should (second-table-drawn-p)))))

(ert-deftest jit/revert-keeps-parse-tree-right ()
  "Reverting to a changed file leaves the same parse tree as a fresh parse.
A parse from the after-change hook while `insert-file-contents' replaces
text left the heading inside the paragraph's section for good."
  (let ((file (make-temp-file "markdown-modern" nil ".md")))
    (unwind-protect
        (cl-labels ((tree (node)
                      (cons (list (treesit-node-type node)
                                  (treesit-node-start node)
                                  (treesit-node-end node))
                            (mapcar #'tree (treesit-node-children node t)))))
          (with-temp-file file (insert "Pa\n\nb.\n\n## B\n"))
          (with-current-buffer (find-file-noselect file t)
            (unwind-protect
                (progn
                  (markdown-modern-mode)
                  (jit-lock-fontify-now)
                  (with-temp-file file (insert "Pa\n\nb, more.\n\n## B\n"))
                  (revert-buffer t t t)
                  (jit-lock-fontify-now)
                  (let ((fresh (treesit-parser-create 'markdown nil t)))
                    (unwind-protect
                        (should (equal (tree (treesit-parser-root-node
                                              markdown-modern-ts--parser))
                                       (tree (treesit-parser-root-node fresh))))
                      (treesit-parser-delete fresh))))
              (set-buffer-modified-p nil)
              (kill-buffer))))
      (delete-file file))))

(defmacro markdown-modern-jit-test--with-shown-table (&rest body)
  "Show text, a table of tall rows and more text in the only window; run BODY.
On a graphical display the rows are drawn as display strings of several
lines each, as with the thin grid lines."
  (declare (indent 0))
  `(save-window-excursion
     (delete-other-windows)
     (with-temp-buffer
       (switch-to-buffer (current-buffer))
       (let ((markdown-modern-table-max-width 30)
             (cell (mapconcat #'identity (make-list 12 "word") " ")))
         (dotimes (_ 10) (insert "Some text.\n\n"))
         (insert "| a | b |\n|---|---|\n")
         (dotimes (_ 6) (insert (format "| %s | %s |\n" cell cell)))
         (dotimes (_ 60) (insert "\nMore text.\n"))
         (markdown-modern-mode)
         (jit-lock-fontify-now)
         ,@body))))

(ert-deftest jit/pixel-scroll-up-past-table-header ()
  "A pixel scroll up from the first table row moves above it.
The hidden delimiter row must not leave an invisible line there."
  (skip-unless (display-graphic-p))
  (require 'pixel-scroll)
  (markdown-modern-jit-test--with-shown-table
    (goto-char (point-min))
    (search-forward "| word")
    (let ((row (line-beginning-position)))
      (goto-char (point-max))
      (set-window-start nil row)
      (set-window-vscroll nil 0 t)
      (redisplay t)
      (pixel-scroll-precision-scroll-up 5)
      (should (< (window-start) row)))))

(ert-deftest jit/pixel-scroll-gets-past-tall-table-rows ()
  "Pixel scrolling down gets past a table with `scroll-margin' set.
Redisplay keeps point out of the margin; when it finds no place for point
in a tall row it scrolled the window back, so the scroll stayed there."
  (skip-unless (display-graphic-p))
  (require 'pixel-scroll)
  (let ((scroll-margin 7))
    (markdown-modern-jit-test--with-shown-table
      (let ((table-end (progn (goto-char (point-min))
                              (search-forward "More text")
                              (point))))
        (goto-char (point-min))
        (redisplay t)
        (catch 'past
          (dotimes (_ 300)
            (pixel-scroll-precision-scroll-down 30)
            (redisplay t)
            (when (> (window-start) table-end) (throw 'past t))))
        (should (> (window-start) table-end))))))

(ert-deftest jit/window-resize-refits-tables ()
  "Tables are drawn again when a window resize changes the width they fit."
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (insert "| a | b |\n|---|---|\n| 1 | 2 |\n\ntext\n")
      (switch-to-buffer (current-buffer))
      (markdown-modern-mode)
      (jit-lock-fontify-now)
      (should markdown-modern-render--table-display-width)
      (should (get-text-property 1 'fontified))
      ;; Nothing changed: nothing to draw again.
      (markdown-modern--refit-tables)
      (should (get-text-property 1 'fontified))
      (split-window-right)
      (markdown-modern--refit-tables)
      (should-not (get-text-property 1 'fontified)))))

(defun markdown-modern-jit-test--run-local-hook (hook &rest args)
  "Call the current buffer's own functions on HOOK with ARGS.
Redisplay runs the window change hooks this way, but batch Emacs does not
redisplay, so a test has to run them itself."
  (dolist (fn (symbol-value hook))
    (unless (eq fn t) (apply fn args))))

(defmacro markdown-modern-jit-test--with-two-windows (&rest body)
  "Run BODY with a table buffer in a narrow and a wide window, tables drawn.
BODY can use `buffer', `narrow' and `wide'.  The wide window is selected."
  (declare (indent 0))
  `(save-window-excursion
     (delete-other-windows)
     (with-temp-buffer
       (insert "| a | b |\n|---|---|\n| 1 | 2 |\n\ntext\n")
       (let* ((buffer (current-buffer))
              (narrow (selected-window))
              (wide (split-window-right 28)))
         (ignore buffer narrow wide)
         (set-window-buffer narrow buffer)
         (set-window-buffer wide buffer)
         (select-window wide)
         (markdown-modern-mode)
         (jit-lock-fontify-now)
         (should (get-text-property 1 'fontified))
         ,@body))))

(ert-deftest jit/narrower-window-on-buffer-refits-tables ()
  "Showing the buffer in a narrower window draws its tables again."
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (insert "| a | b |\n|---|---|\n| 1 | 2 |\n\ntext\n")
      (let* ((buffer (current-buffer))
             (narrow (selected-window))
             (wide (split-window-right 28)))
        (select-window wide)
        (switch-to-buffer buffer)
        (markdown-modern-mode)
        (jit-lock-fontify-now)
        (should (get-text-property 1 'fontified))
        (set-window-buffer narrow buffer)
        (markdown-modern-jit-test--run-local-hook
         'window-buffer-change-functions narrow)
        (should-not (get-text-property 1 'fontified))))))

(ert-deftest jit/narrow-window-leaving-buffer-refits-tables ()
  "When the narrowest window shows another buffer, tables widen again.
Emacs runs the hook of the buffer the window left, with that buffer current,
also when the window is on another frame."
  (markdown-modern-jit-test--with-two-windows
    (set-window-buffer narrow (get-buffer-create "*Messages*"))
    (markdown-modern-jit-test--run-local-hook
     'window-buffer-change-functions narrow)
    (should-not (get-text-property 1 'fontified))))

(ert-deftest jit/narrow-window-deleted-refits-tables ()
  "When the narrowest window is deleted, tables widen again."
  (markdown-modern-jit-test--with-two-windows
    (delete-window narrow)
    (markdown-modern-jit-test--run-local-hook 'window-configuration-change-hook)
    (should-not (get-text-property 1 'fontified))))

(ert-deftest jit/deleted-frame-refits-tables ()
  "Deleting a frame refits the tables of every buffer it showed.
No window change hook runs for a frame that is gone."
  (markdown-modern-jit-test--with-two-windows
    (should (memq #'markdown-modern--refit-tables-everywhere
                  after-delete-frame-functions))
    (delete-window narrow)
    (with-temp-buffer
      (markdown-modern--refit-tables-everywhere (selected-frame)))
    (should-not (get-text-property 1 'fontified))))

(ert-deftest jit/line-numbers-refit-tables ()
  "Turning on line numbers draws tables again, in the width that is left."
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (insert "| a | b |\n|---|---|\n| 1 | 2 |\n\ntext\n")
      (switch-to-buffer (current-buffer))
      (markdown-modern-mode)
      (jit-lock-fontify-now)
      (should (get-text-property 1 'fontified))
      (display-line-numbers-mode 1)
      (should-not (get-text-property 1 'fontified)))))

;;; Block-level region extension

(ert-deftest jit/extend-region-covers-fenced-block ()
  "A sub-range inside a fenced code block expands to the whole block."
  (markdown-modern-jit-test--with-buffer
      "before\n\n```python\nline1\nline2\nline3\n```\n\nafter\n"
    (let* ((fence-open (progn (goto-char (point-min))
                              (search-forward "```python")
                              (match-beginning 0)))
           (mid (progn (search-forward "line2") (match-beginning 0)))
           (bounds (markdown-modern--extend-region-to-blocks mid mid)))
      ;; The extended region must include the opening fence and the closing one.
      (should (<= (car bounds) fence-open))
      (should (>= (cdr bounds)
                  (progn (goto-char (point-max))
                         (search-backward "```")
                         (match-end 0)))))))

(ert-deftest jit/partial-list-fontify-reports-whole-container ()
  "A nested item refresh includes its siblings but stops before the next block."
  (markdown-modern-jit-test--with-buffer
      "before\n\n- parent\n  - child **bold**\n- sibling\n\n# After\n"
    (search-forward "- parent")
    (let ((start (match-beginning 0)))
      (search-forward "bold")
      (let ((mid (match-beginning 0))
            (end (progn (search-forward "# After") (match-beginning 0))))
        (should (equal (markdown-modern--jit-fontify mid (1+ mid))
                       `(jit-lock-bounds ,start . ,end)))
        (should-not (get-char-property end 'display))))))

;;; Reveal-at-point granularity

(ert-deftest jit/markup-element-at-heading ()
  "Point on a heading reveals the whole heading block."
  (markdown-modern-jit-test--with-buffer "# Heading One\n\nbody\n"
    (goto-char 4) ;; inside "Heading"
    (let ((r (markdown-modern--markup-element-at (point))))
      (should r)
      (should (= (car r) 1))
      ;; spans at least through the heading text
      (should (>= (cdr r) 13)))))

(ert-deftest jit/markup-element-at-emphasis ()
  "Point inside emphasis reveals just that inline span, not the paragraph."
  (markdown-modern-jit-test--with-buffer "plain *emph* word\n"
    (let ((star (progn (goto-char (point-min)) (search-forward "*emph") (match-beginning 0))))
      (goto-char (1+ star)) ;; inside the emphasis run
      (let ((r (markdown-modern--markup-element-at (point))))
        (should r)
        ;; The span is the emphasis element, much smaller than the whole line.
        (should (< (- (cdr r) (car r)) 10))
        (should (<= (car r) star))))))

(ert-deftest jit/markup-element-at-plain-prose-is-nil ()
  "Point in plain prose reveals nothing."
  (markdown-modern-jit-test--with-buffer "just some plain words here\n"
    (goto-char 6)
    (should-not (markdown-modern--markup-element-at (point)))))

;;; Reveal keeps styling

(ert-deftest jit/reveal-shows-markup-but-keeps-styling ()
  "Revealing an element shows its raw markers but preserves its face.
After reveal there must be no marker-hiding (display) overlays in the span,
but the styling face overlay (bold) must remain."
  (markdown-modern-jit-test--with-buffer "text **bold** end\n"
    (let* ((pos (progn (goto-char (point-min)) (search-forward "bold") (match-beginning 0)))
           (region (markdown-modern--markup-element-at pos)))
      (should region)
      (setq markdown-modern--revealed-region region)
      ;; Re-render the whole buffer the way jit-lock would on scroll; the
      ;; reveal guard should re-reveal markup while keeping faces.
      (markdown-modern--jit-fontify (point-min) (point-max))
      (let ((display-ovs 0) (face-ovs 0))
        (dolist (ov (markdown-modern-jit-test--markdown-modern-overlays (car region) (cdr region)))
          (when (overlay-get ov 'display) (setq display-ovs (1+ display-ovs)))
          (when (and (overlay-get ov 'face) (not (overlay-get ov 'display)))
            (setq face-ovs (1+ face-ovs))))
        ;; Markers are visible (no display overlays hide them) ...
        (should (= display-ovs 0))
        ;; ... but the bold styling is preserved.
        (should (> face-ovs 0))))))

;;; Mermaid image cache idempotency

(ert-deftest jit/mermaid-image-is-cached ()
  "Rendering the same SVG twice reuses the cached image object."
  (markdown-modern-jit-test--with-buffer "xxxxx\n"
    (let ((svg "<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>")
          (image-calls 0)
          img1 img2)
      ;; Check caching even on builds without image support.
      (cl-letf (((symbol-function 'create-image)
                 (lambda (&rest args)
                   (cl-incf image-calls)
                   (cons 'image args))))
        (markdown-modern-render--display-mermaid-svg 1 2 svg "k")
        (setq img1 (overlay-get (car (markdown-modern-jit-test--markdown-modern-overlays 1 2)) 'display))
        (markdown-modern-render--display-mermaid-svg 1 2 svg "k")
        (setq img2 (overlay-get (car (markdown-modern-jit-test--markdown-modern-overlays 1 2)) 'display))
        (should img1)
        (should (eq img1 img2))
        (should (= image-calls 1))))))

;;; Inline markup inside headings (tree-sitter path)

(ert-deftest jit/heading-renders-inline-code-span ()
  "Inline code spans inside a heading are rendered (backticks hidden).
The heading renderer must descend into its own inline markup."
  (with-temp-buffer
    (setq-local markdown-modern--rendering-enabled t)
    (markdown-modern-render--init)
    (insert "## A `code` and `more` heading\n")
    (markdown-modern-ts--init)
    (markdown-modern--jit-fontify (point-min) (point-max))
    (let ((delims 0) (contents 0))
      (dolist (ov (overlays-in (point-min) (point-max)))
        (pcase (overlay-get ov 'markdown-modern-type)
          ('code-delim (setq delims (1+ delims)))
          ('code-content (setq contents (1+ contents)))))
      ;; Two spans: 4 hidden delimiter overlays, 2 styled content overlays.
      (should (= delims 4))
      (should (= contents 2)))))

;;; Mouse wheel scrolling

(defmacro markdown-modern-jit-test--with-wheel-window (&rest body)
  "Show a buffer of numbered lines in the selected window and run BODY."
  (declare (indent 0))
  `(save-window-excursion
     (delete-other-windows)
     (with-temp-buffer
       (dotimes (i 60) (insert (format "line %02d\n" i)))
       (switch-to-buffer (current-buffer))
       (set-window-parameter nil 'markdown-modern--wheel-last nil)
       ,@body)))

(defun markdown-modern-jit-test--line-start (n)
  "Return the start of line N, counting from 1."
  (save-excursion (goto-char (point-min)) (forward-line (1- n)) (point)))

(ert-deftest jit/wheel-mode-installs-scroll-functions ()
  "The mode scrolls the wheel through its own functions, in its buffer only."
  (with-temp-buffer
    (markdown-modern-mode)
    (should (eq mwheel-scroll-up-function #'markdown-modern--wheel-up))
    (should (eq mwheel-scroll-down-function #'markdown-modern--wheel-down))
    (should (local-variable-p 'mwheel-scroll-up-function))))

(ert-deftest jit/wheel-step-undone-by-redisplay-moves-to-next-line ()
  "A wheel step that redisplay moved back to its start goes to the next line.
Here the last step went from the start of line 10 to partway through it, and
redisplay put the start back."
  (markdown-modern-jit-test--with-wheel-window
    (let ((start (markdown-modern-jit-test--line-start 10))
          (last-command 'mwheel-scroll))
      (set-window-start nil start)
      (goto-char start)
      (set-window-parameter nil 'markdown-modern--wheel-last
                            (list #'scroll-up start (+ start 3)))
      (markdown-modern--wheel-up 1)
      (should (= (window-start) (markdown-modern-jit-test--line-start 11)))
      (should (>= (point) (window-start))))))

(ert-deftest jit/wheel-step-undone-backward-moves-to-previous-line ()
  "Scrolling back, an undone step goes to the previous line's start."
  (markdown-modern-jit-test--with-wheel-window
    (let ((start (+ (markdown-modern-jit-test--line-start 10) 3))
          (last-command 'mwheel-scroll))
      (set-window-start nil start)
      (set-window-parameter nil 'markdown-modern--wheel-last
                            (list #'scroll-down start (1- start)))
      (markdown-modern--wheel-down 1)
      (should (= (window-start) (markdown-modern-jit-test--line-start 10))))))

(ert-deftest jit/wheel-step-scrolls-normally-otherwise ()
  "A wheel step scrolls as usual unless the last wheel step was undone."
  (markdown-modern-jit-test--with-wheel-window
    (let* ((start (markdown-modern-jit-test--line-start 10))
           (calls 0)
           (scroll (lambda (_amount) (setq calls (1+ calls)))))
      (set-window-start nil start)
      ;; The last step's start was kept: nothing was undone.
      (let ((last-command 'mwheel-scroll))
        (set-window-parameter nil 'markdown-modern--wheel-last
                              (list scroll start start))
        (markdown-modern--wheel-scroll scroll 1))
      ;; Another command ran since the last wheel step.
      (let ((last-command 'next-line))
        (set-window-parameter nil 'markdown-modern--wheel-last
                              (list scroll start (1+ start)))
        (markdown-modern--wheel-scroll scroll 1))
      ;; The last step went the other way.
      (let ((last-command 'mwheel-scroll))
        (set-window-parameter nil 'markdown-modern--wheel-last
                              (list #'scroll-down start (1+ start)))
        (markdown-modern--wheel-scroll scroll 1))
      (should (= calls 3))
      (should (= (window-start) start)))))

(provide 'markdown-modern-jit-test)
;;; markdown-modern-jit-test.el ends here
