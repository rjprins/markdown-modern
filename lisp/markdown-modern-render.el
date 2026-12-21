;;; markdown-modern-render.el --- Rendering engine for markdown-modern -*- lexical-binding: t; -*-

;; Copyright (C) 2026 markdown-modern contributors

;; This file is part of markdown-modern.

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; Rendering engine for markdown-modern.
;; Manages overlays, text properties, and display properties.

;;; Code:

(require 'cl-lib)
(require 'face-remap)
(require 'subr-x)
(require 'url-parse)
(require 'url-util)
(require 'xref)
(require 'markdown-modern-mermaid)

(declare-function markdown-modern-focus-diagram "markdown-modern-diagram")

;; Variables defined in markdown-modern-ts.el

;; Variables defined in markdown-modern.el
(defvar markdown-modern--rendering-enabled)
(defvar markdown-modern--revealed-region)
(defvar markdown-modern-display-images)
(defvar markdown-modern-image-max-width)
(defvar markdown-modern-image-max-height)
(defvar markdown-modern-left-margin)
(defvar markdown-modern-code-block-syntax-highlight)
(defvar markdown-modern-join-paragraph-lines)

;; Variables defined later in this file
(defvar markdown-modern-math-block-scale)

;; Functions defined in markdown-modern-ts.el
(declare-function markdown-modern-ts--elements-in-region "markdown-modern-ts")
(declare-function markdown-modern-ts--inline-elements-in "markdown-modern-ts")
(declare-function markdown-modern-ts--literal-inline-at-p "markdown-modern-ts")
(declare-function markdown-modern-ts--literal-block-at-p "markdown-modern-ts")
(declare-function markdown-modern-ts--children "markdown-modern-ts")
(declare-function markdown-modern-node-type "markdown-modern-ts")
(declare-function markdown-modern-node-start "markdown-modern-ts")
(declare-function markdown-modern-node-end "markdown-modern-ts")
(declare-function markdown-modern-node-level "markdown-modern-ts")
(declare-function markdown-modern-node-language "markdown-modern-ts")
(declare-function markdown-modern-node-properties "markdown-modern-ts")
(declare-function markdown-modern-node-treesit-node "markdown-modern-ts")
(declare-function treesit-node-type "treesit.c")
(declare-function treesit-node-parent "treesit.c")
(declare-function markdown-modern-ts--reference-link-parts "markdown-modern-ts")

;;; Internal Variables

(defvar-local markdown-modern-render--overlays nil
  "List of active overlays in the buffer.")

(defvar-local markdown-modern-render--overlay-pool nil
  "Pool of reusable overlays.")

(defvar-local markdown-modern-render--rendering-p nil
  "Non-nil when rendering is in progress.")

(defvar-local markdown-modern-render--active-soft-breaks nil
  "Soft-break overlays of the unfolded paragraph, shown as source newlines.")

(defvar-local markdown-modern-render--unfolded nil
  "Marker in the paragraph that shows its source lines, or nil.")

;;; Display Character Sets

(defvar markdown-modern-render--bullet-chars '(?● ?○ ?■ ?□)
  "Characters for unordered list bullets at each nesting level.")

(defvar markdown-modern-render--checkbox-chars
  '((unchecked . ?☐)
    (checked . ?☑)
    (partial . ?☒))
  "Characters for task list checkboxes.")

(defvar markdown-modern-render--hr-char ?─
  "Character used for horizontal rules.")

(defvar markdown-modern-render--table-chars
  '((top-left . ?┌)
    (top-right . ?┐)
    (bottom-left . ?└)
    (bottom-right . ?┘)
    (horizontal . ?─)
    (vertical . ?│)
    (cross . ?┼)
    (t-down . ?┬)
    (t-up . ?┴)
    (t-right . ?├)
    (t-left . ?┤))
  "Characters for table borders.")

(defvar markdown-modern-render--blockquote-char ?▌
  "Character for blockquote left border.")

(defvar markdown-modern-render--newline-mark "↵"
  "String that marks a source newline in the paragraph being edited.")

;;; Initialization

(defun markdown-modern-render--init ()
  "Initialize the rendering engine for current buffer."
  (setq markdown-modern-render--overlays '())
  (setq markdown-modern-render--overlay-pool '())
  (setq markdown-modern-render--active-soft-breaks nil)
  (setq markdown-modern-render--unfolded nil)
  (markdown-modern-render--setup-display-chars))

(defun markdown-modern-render--setup-display-chars ()
  "Set up display characters based on environment."
  (cond
   ;; GUI Emacs - use Unicode
   ((display-graphic-p)
    (setq markdown-modern-render--bullet-chars '(?● ?○ ?■ ?□))
    (setq markdown-modern-render--checkbox-chars '((unchecked . ?☐) (checked . ?☑)))
    (setq markdown-modern-render--hr-char ?─)
    (setq markdown-modern-render--blockquote-char ?▌)
    (setq markdown-modern-render--newline-mark "↵"))
   ;; Terminal with Unicode
   ((char-displayable-p ?●)
    (setq markdown-modern-render--bullet-chars '(?● ?○ ?◆ ?◇))
    (setq markdown-modern-render--checkbox-chars '((unchecked . ?☐) (checked . ?☑)))
    (setq markdown-modern-render--hr-char ?─)
    (setq markdown-modern-render--blockquote-char ?│)
    (setq markdown-modern-render--newline-mark
          (if (char-displayable-p ?↵) "↵" "$")))
   ;; Basic ASCII terminal
   (t
    (setq markdown-modern-render--bullet-chars '(?* ?- ?+ ?.))
    (setq markdown-modern-render--checkbox-chars '((unchecked . ?\[) (checked . ?x)))
    (setq markdown-modern-render--hr-char ?-)
    (setq markdown-modern-render--blockquote-char ?|)
    (setq markdown-modern-render--newline-mark "$"))))

;;; Overlay Management

(defun markdown-modern-render--get-overlay (start end)
  "Get an overlay for region START to END, reusing from pool if possible."
  (let ((ov (or (pop markdown-modern-render--overlay-pool)
                (make-overlay start end nil t nil))))
    (move-overlay ov start end)
    ;; Clear any existing properties when reusing from pool
    (overlay-put ov 'display nil)
    (overlay-put ov 'face nil)
    (overlay-put ov 'invisible nil)
    (overlay-put ov 'before-string nil)
    (overlay-put ov 'after-string nil)
    (overlay-put ov 'wrap-prefix nil)
    (overlay-put ov 'line-prefix nil)
    (overlay-put ov 'priority nil)
    (overlay-put ov 'keymap nil)
    (overlay-put ov 'mouse-face nil)
    (overlay-put ov 'help-echo nil)
    (overlay-put ov 'follow-link nil)
    (overlay-put ov 'markdown-modern-url nil)
    ;; Set standard properties
    (overlay-put ov 'markdown-modern t)
    (overlay-put ov 'evaporate t)
    (push ov markdown-modern-render--overlays)
    ov))

(defun markdown-modern-render--release-overlay (ov)
  "Release overlay OV back to the pool."
  (setq markdown-modern-render--active-soft-breaks
        (delq ov markdown-modern-render--active-soft-breaks))
  (when (overlay-buffer ov)
    (overlay-put ov 'display nil)
    (overlay-put ov 'face nil)
    (overlay-put ov 'invisible nil)
    (overlay-put ov 'before-string nil)
    (overlay-put ov 'after-string nil)
    (overlay-put ov 'help-echo nil)
    (delete-overlay ov)
    (setq markdown-modern-render--overlays (delq ov markdown-modern-render--overlays))
    (push ov markdown-modern-render--overlay-pool)))

(defun markdown-modern-render--clear-region (start end)
  "Clear all markdown-modern overlays in region from START to END."
  (dolist (ov (overlays-in start end))
    (when (overlay-get ov 'markdown-modern)
      (markdown-modern-render--release-overlay ov))))

(defun markdown-modern-render--clear-all ()
  "Clear all markdown-modern overlays in the buffer."
  (dolist (ov markdown-modern-render--overlays)
    (when (overlay-buffer ov)
      (delete-overlay ov)))
  (setq markdown-modern-render--overlays nil)
  (setq markdown-modern-render--overlay-pool nil)
  (setq markdown-modern-render--active-soft-breaks nil)
  (setq markdown-modern-render--unfolded nil))

;;; Core Rendering Functions

(defun markdown-modern-render--element-in-table-p (elem-start table-regions)
  "Return non-nil if ELEM-START is inside one of TABLE-REGIONS."
  (cl-some (lambda (region)
             (and (>= elem-start (car region))
                  (<= elem-start (cdr region))))
           table-regions))

(defun markdown-modern-render--render-region (start end)
  "Render markdown elements in region from START to END.
The region grows to cover every block that overlaps it, so each overlay is
cleared before it is drawn again.  Return the rendered region as a cons
\(START . END), or nil when nothing was rendered."
  (when (and (not markdown-modern-render--rendering-p)
             markdown-modern--rendering-enabled)
    (let ((markdown-modern-render--rendering-p t)
          (inhibit-read-only t)
          (elements (markdown-modern-ts--elements-in-region start end)))
      ;; A block that overlaps the region can extend past it: the query
      ;; returns a list for any item in it, and a list renders all its items.
      ;; Query the grown region again for the nested blocks it now covers.
      (let ((block-start (apply #'min start
                                (mapcar #'markdown-modern-node-start elements)))
            (block-end (apply #'max end
                              (mapcar #'markdown-modern-node-end elements))))
        (when (or (< block-start start) (> block-end end))
          (setq start block-start
                end block-end
                elements (markdown-modern-ts--elements-in-region start end))))
      (with-silent-modifications
        (markdown-modern-render--clear-region start end)
        (dolist (elem elements)
          (markdown-modern-render--render-element elem)))
      ;; Rendering shows every soft break as a space.
      (markdown-modern-render--sync-soft-breaks)
      (cons start end))))

(defun markdown-modern-render--unrender-region (start end)
  "Remove rendering from region START to END."
  (with-silent-modifications
    (markdown-modern-render--clear-region start end)))

(defun markdown-modern-render--reveal-markup (start end)
  "Reveal raw markup in START..END while preserving styling.
Releases only the overlays that hide or replace source text (those carrying
a `display' property: the marker/delimiter \"\" overlays, plus table, bullet,
image and similar replacements), so the markdown syntax becomes visible.
Overlays that merely apply a face (heading size, bold, italic, code colour)
are kept, so revealed text stays formatted.  Soft breaks keep prose flowing
even when the surrounding inline markup is revealed."
  (with-silent-modifications
    (dolist (ov (overlays-in start end))
      (when (and (overlay-get ov 'markdown-modern)
                 (overlay-get ov 'display))
        (pcase (overlay-get ov 'markdown-modern-type)
          ('soft-break
           ;; Expose any continuation prefix covered by the replacement, but
           ;; keep the newline itself rendered as a space.
           (move-overlay ov (overlay-start ov) (1+ (overlay-start ov))))
          ('soft-break-whitespace nil)
          (_ (markdown-modern-render--release-overlay ov)))))))

;;; Element Rendering Dispatch

(defun markdown-modern-render--render-element (elem)
  "Render a single element ELEM."
  (when elem
    (pcase (markdown-modern-node-type elem)
      ;; Headings
      ('heading (markdown-modern-render--heading elem))
      ;; Inline formatting
      ('strong (markdown-modern-render--strong elem))
      ('emphasis (markdown-modern-render--emphasis elem))
      ('strikethrough (markdown-modern-render--strikethrough elem))
      ('code-span (markdown-modern-render--code-span elem))
      ;; Links and images
      ('link (markdown-modern-render--link elem))
      ('link-ref (markdown-modern-render--reference-link elem))
      ('link-ref-collapsed (markdown-modern-render--reference-link elem))
      ('link-shortcut (markdown-modern-render--reference-link elem))
      ('link-ref-def (markdown-modern-render--link-definition-lines
                      (markdown-modern-node-start elem)
                      (markdown-modern-node-end elem)))
      ('image (markdown-modern-render--image elem))
      ('autolink (markdown-modern-render--autolink elem))
      ('escape (markdown-modern-render--backslash elem))
      ('hard-break (markdown-modern-render--backslash elem))
      ;; Block elements
      ('code-block (markdown-modern-render--code-block elem))
      ('code-block-indented (markdown-modern-render--indented-code-block elem))
      ('blockquote (markdown-modern-render--blockquote elem))
      ('list (markdown-modern-render--list elem))
      ('list-item (markdown-modern-render--list-item elem))
      ('hr (markdown-modern-render--hr elem))
      ('table (markdown-modern-render--table elem))
      ;; Extended elements
      ('footnote-ref (markdown-modern-render--footnote-ref elem))
      ('math (markdown-modern-render--math elem))
      ('math-block (markdown-modern-render--math-block elem))
      ;; Paragraphs: parse and render inline elements
      ('paragraph (markdown-modern-render--paragraph elem))
      ;; Default: no special rendering
      (_ nil))))

;;; Paragraph Rendering

(defun markdown-modern-render--paragraph (elem)
  "Render paragraph ELEM by parsing and rendering its inline elements."
  (let ((start (markdown-modern-node-start elem))
        (end (markdown-modern-node-end elem)))
    (if (markdown-modern-render--link-definitions-only-p start end)
        ;; The parser reads some definitions as a paragraph.
        (markdown-modern-render--link-definition-lines start end)
      (let ((inlines (markdown-modern-ts--inline-elements-in start end)))
        (dolist (inline-elem inlines)
          (ignore-errors
            (markdown-modern-render--render-element inline-elem)))
        (when markdown-modern-join-paragraph-lines
          (markdown-modern-render--soft-breaks start end inlines))))))

(defun markdown-modern-render--soft-breaks (start end inlines)
  "Display ordinary paragraph newlines in START..END as spaces.
INLINES identifies literal spans whose newlines must not be treated as prose.
Keep source text intact, and preserve the final newline and explicit Markdown
hard breaks (two trailing spaces or an unescaped backslash)."
  (save-excursion
    (goto-char start)
    (while (re-search-forward "\r?\n" end t)
      (let* ((newline-start (match-beginning 0))
             (newline (1- (point)))
             (break-end (point))
             (break-start newline-start)
             (slashes 0))
        (save-excursion
          (goto-char newline-start)
          (while (and (> (point) start) (eq (char-before) ?\\))
            (cl-incf slashes)
            (backward-char))
          (goto-char newline-start)
          (skip-chars-backward " \t" start)
          (setq break-start (point)))
        ;; Indentation and repeated quote prefixes belong to the soft break.
        (skip-chars-forward " \t" end)
        (while (and (< (point) end) (looking-at ">[ \t]?"))
          (goto-char (min end (match-end 0)))
          (skip-chars-forward " \t" end))
        (setq break-end (point))
        (unless (or (>= break-end end)
                    (memq (char-after) '(?\r ?\n))
                    (= (mod slashes 2) 1)
                    (and (> newline-start (1+ start))
                         (eq (char-before newline-start) ?\s)
                         (eq (char-before (1- newline-start)) ?\s))
                    (markdown-modern-ts--literal-inline-at-p newline)
                    (cl-some (lambda (el)
                               (and (memq (markdown-modern-node-type el)
                                          '(code-span image autolink))
                                    (<= (markdown-modern-node-start el) newline)
                                    (< newline (markdown-modern-node-end el))))
                             inlines))
          ;; Keep the replacement's start on LF so keyboard traversal can
          ;; reach it, even when trailing whitespace or CR is also hidden.
          (when (< break-start newline)
            (let ((ov (markdown-modern-render--get-overlay break-start newline)))
              (overlay-put ov 'display "")
              (overlay-put ov 'markdown-modern-type 'soft-break-whitespace)))
          (let ((ov (markdown-modern-render--get-overlay newline break-end)))
            (overlay-put ov 'display " ")
            ;; Override the quote marker on a joined continuation line.
            (overlay-put ov 'priority 200)
            (overlay-put ov 'markdown-modern-type 'soft-break)))))))

(defun markdown-modern-render--soft-break-at (newline)
  "Return the soft-break overlay that starts at NEWLINE, or nil."
  (cl-find-if (lambda (ov)
                (and (eq (overlay-get ov 'markdown-modern-type) 'soft-break)
                     (= (overlay-start ov) newline)))
              (overlays-at newline)))

(defun markdown-modern-render--soft-breaks-around (pos)
  "Return the soft-break overlays that join the source line at POS to others.
These are the newlines of the displayed paragraph that contains POS, in
buffer order."
  (save-excursion
    (let ((above nil)
          (below nil)
          ov)
      (goto-char pos)
      (beginning-of-line)
      (while (and (> (point) (point-min))
                  (setq ov (markdown-modern-render--soft-break-at (1- (point)))))
        (push ov above)
        (forward-line -1))
      (goto-char pos)
      (end-of-line)
      (while (and (< (point) (point-max))
                  (setq ov (markdown-modern-render--soft-break-at (point))))
        (push ov below)
        (forward-line 1)
        (end-of-line))
      (nconc above (nreverse below)))))

(defun markdown-modern-render--same-overlays-p (a b)
  "Return non-nil if the overlay lists A and B are the same."
  (and (= (length a) (length b))
       (cl-every #'eq a b)))

(defun markdown-modern-render--sync-soft-breaks ()
  "Show source newlines in the unfolded paragraph, and spaces elsewhere.
Mark each source newline of the unfolded paragraph, with the cursor drawn on
the mark, so it is clear which lines will join again."
  (let ((breaks (and markdown-modern-render--unfolded
                     (markdown-modern-render--soft-breaks-around
                      markdown-modern-render--unfolded))))
    (unless (markdown-modern-render--same-overlays-p
             breaks markdown-modern-render--active-soft-breaks)
      (dolist (ov markdown-modern-render--active-soft-breaks)
        (when (and (overlay-buffer ov) (not (memq ov breaks)))
          (overlay-put ov 'display " ")
          (overlay-put ov 'before-string nil)))
      (dolist (ov breaks)
        (overlay-put ov 'display nil)
        (overlay-put ov 'before-string
                     (propertize markdown-modern-render--newline-mark
                                 'face 'markdown-modern-delimiter
                                 'cursor t)))
      (setq markdown-modern-render--active-soft-breaks breaks))))

(defun markdown-modern-render--unfold-paragraph (pos)
  "Show the source lines of the paragraph at POS, and join all others.
When POS is nil, join the lines of every paragraph."
  (cond
   (pos
    (unless markdown-modern-render--unfolded
      (setq markdown-modern-render--unfolded (make-marker)))
    (set-marker markdown-modern-render--unfolded pos))
   (markdown-modern-render--unfolded
    (set-marker markdown-modern-render--unfolded nil)
    (setq markdown-modern-render--unfolded nil)))
  (markdown-modern-render--sync-soft-breaks))

(defun markdown-modern-render--unfolded-at-p (pos)
  "Return non-nil if POS is in the paragraph that shows its source lines."
  (when markdown-modern-render--unfolded
    (if markdown-modern-render--active-soft-breaks
        (markdown-modern-render--same-overlays-p
         (markdown-modern-render--soft-breaks-around pos)
         markdown-modern-render--active-soft-breaks)
      ;; A paragraph of one line has no soft breaks.
      (save-excursion
        (goto-char pos)
        (<= (line-beginning-position)
            markdown-modern-render--unfolded
            (line-end-position))))))

;;; Inline Element Rendering

(defun markdown-modern-render--heading (elem)
  "Render heading element ELEM."
  (let* ((start (markdown-modern-node-start elem))
         (end (markdown-modern-node-end elem))
         (level (or (markdown-modern-node-level elem) 1))
         (face (intern (format "markdown-modern-heading-%d" (min level 6)))))
    ;; Find the marker (### )
    (save-excursion
      (goto-char start)
      (when (looking-at "^\\(#\\{1,6\\}\\)[ \t]*")
        (let ((marker-end (match-end 0))
              (content-start (match-end 0)))
          ;; Hide the marker
          (let ((ov (markdown-modern-render--get-overlay start marker-end)))
            (overlay-put ov 'display "")
            (overlay-put ov 'markdown-modern-type 'heading-marker))
          ;; Apply the heading face over the whole line (markers included), so
          ;; when the markers are revealed at point they appear at the heading's
          ;; size.  While rendered they stay hidden by the display "" overlay.
          (let ((ov (markdown-modern-render--get-overlay start end)))
            (overlay-put ov 'face face)
            (overlay-put ov 'markdown-modern-type 'heading-content))
          ;; Render inline markup inside the heading (code spans, emphasis,
          ;; links).  Under tree-sitter these are not returned as separate
          ;; block elements, so the heading must descend into them itself,
          ;; the way paragraphs do.
          (dolist (inline (markdown-modern-ts--inline-elements-in content-start end))
            (ignore-errors (markdown-modern-render--render-element inline))))))))

(defun markdown-modern-render--delimited (elem width face type)
  "Hide the WIDTH-character delimiters of ELEM and show its content in FACE.
TYPE names the overlays: TYPE-delim for the delimiters, TYPE-content for
the content.  Take the delimiters from the node's bounds: a regexp can
end the span at the first delimiter of a nested one, as in ***a***."
  (let* ((start (markdown-modern-node-start elem))
         (end (markdown-modern-node-end elem))
         (content-start (+ start width))
         (content-end (- end width)))
    (when (and (< content-start content-end)
               (memq (char-after start) '(?* ?_))
               (memq (char-before end) '(?* ?_)))
      (let ((ov (markdown-modern-render--get-overlay start content-start)))
        (overlay-put ov 'display "")
        (overlay-put ov 'markdown-modern-type (intern (format "%s-delim" type))))
      ;; High priority to override backgrounds.
      (let ((ov (markdown-modern-render--get-overlay content-start content-end)))
        (overlay-put ov 'face face)
        (overlay-put ov 'markdown-modern-type (intern (format "%s-content" type)))
        (overlay-put ov 'priority 100))
      (let ((ov (markdown-modern-render--get-overlay content-end end)))
        (overlay-put ov 'display "")
        (overlay-put ov 'markdown-modern-type (intern (format "%s-delim" type)))))))

(defun markdown-modern-render--strong (elem)
  "Render strong/bold element ELEM."
  (markdown-modern-render--delimited elem 2 'markdown-modern-bold 'strong))

(defun markdown-modern-render--emphasis (elem)
  "Render emphasis/italic element ELEM."
  (markdown-modern-render--delimited elem 1 'markdown-modern-italic 'emphasis))

(defun markdown-modern-render--strikethrough (elem)
  "Render strikethrough element ELEM."
  (let ((start (markdown-modern-node-start elem))
        (end (markdown-modern-node-end elem)))
    (save-excursion
      (goto-char start)
      (when (looking-at "~~\\([^\n\r]*?\\)~~")
        (let ((content-start (match-beginning 1))
              (content-end (match-end 1)))
          ;; Hide opening ~~
          (let ((ov (markdown-modern-render--get-overlay start (+ start 2))))
            (overlay-put ov 'display "")
            (overlay-put ov 'markdown-modern-type 'strike-delim))
          ;; Apply strikethrough face
          (let ((ov (markdown-modern-render--get-overlay content-start content-end)))
            (overlay-put ov 'face 'markdown-modern-strikethrough)
            (overlay-put ov 'markdown-modern-type 'strike-content))
          ;; Hide closing ~~
          (let ((ov (markdown-modern-render--get-overlay (- end 2) end)))
            (overlay-put ov 'display "")
            (overlay-put ov 'markdown-modern-type 'strike-delim)))))))

(defun markdown-modern-render--backslash (elem)
  "Hide the backslash that starts ELEM, an escape or a line break.
`\\*' shows as `*', and a backslash at the end of a line, a hard line
break, shows nothing.  A hard break of two spaces has no backslash."
  (let ((start (markdown-modern-node-start elem)))
    (when (eq (char-after start) ?\\)
      (let ((ov (markdown-modern-render--get-overlay start (1+ start))))
        (overlay-put ov 'display "")
        (overlay-put ov 'markdown-modern-type 'escape-backslash)))))

(defun markdown-modern-render--code-span (elem)
  "Render inline code span element ELEM."
  (let ((start (markdown-modern-node-start elem))
        (end (markdown-modern-node-end elem)))
    (save-excursion
      (goto-char start)
      (when (looking-at "`+\\([^`\n\r]+\\)`+")
        (let* ((backtick-count (- (match-end 0) (match-beginning 0)
                                  (- (match-end 1) (match-beginning 1))))
               (delim-len (/ backtick-count 2))
               (content-start (+ start delim-len))
               (content-end (- end delim-len)))
          ;; Hide opening backticks
          (let ((ov (markdown-modern-render--get-overlay start content-start)))
            (overlay-put ov 'display "")
            (overlay-put ov 'markdown-modern-type 'code-delim))
          ;; Apply code face to content - high priority
          (let ((ov (markdown-modern-render--get-overlay content-start content-end)))
            (overlay-put ov 'face 'markdown-modern-inline-code)
            (overlay-put ov 'markdown-modern-type 'code-content)
            (overlay-put ov 'priority 90))
          ;; Hide closing backticks
          (let ((ov (markdown-modern-render--get-overlay content-end end)))
            (overlay-put ov 'display "")
            (overlay-put ov 'markdown-modern-type 'code-delim)))))))

;;; Link and Image Rendering

(defvar markdown-modern-render--link-keymap
  (let ((map (make-sparse-keymap)))
    ;; Moving point on mouse-down reveals the markup and shifts the label
    ;; before mouse-up can follow it.
    (define-key map [down-mouse-1] #'ignore)
    (define-key map [mouse-1] #'markdown-modern-render--follow-link-at-mouse)
    (define-key map [mouse-2] #'markdown-modern-render--follow-link-at-mouse)
    (define-key map (kbd "RET") #'markdown-modern-render--follow-link-at-point)
    map)
  "Keymap for link overlays.")

(defun markdown-modern-render--link-overlays (start text-start text-end end url)
  "Draw a link from START to END whose label is TEXT-START..TEXT-END.
Hide the markup around the label and make the label follow URL."
  (let ((ov (markdown-modern-render--get-overlay start text-start)))
    (overlay-put ov 'display "")
    (overlay-put ov 'markdown-modern-type 'link-delim))
  (let ((ov (markdown-modern-render--get-overlay text-start text-end)))
    (overlay-put ov 'face 'markdown-modern-link)
    (overlay-put ov 'mouse-face 'highlight)
    (overlay-put ov 'help-echo url)
    (overlay-put ov 'keymap markdown-modern-render--link-keymap)
    (overlay-put ov 'follow-link t)
    (overlay-put ov 'markdown-modern-url url)
    (overlay-put ov 'markdown-modern-type 'link-text))
  (let ((ov (markdown-modern-render--get-overlay text-end end)))
    (overlay-put ov 'display "")
    (overlay-put ov 'markdown-modern-type 'link-delim)))

(defun markdown-modern-render--link (elem)
  "Render link element ELEM."
  (let ((start (markdown-modern-node-start elem))
        (end (markdown-modern-node-end elem)))
    (save-excursion
      (goto-char start)
      (when (looking-at "\\[\\([^]]+\\)\\](\\([^)]+\\))")
        (markdown-modern-render--link-overlays
         start (match-beginning 1) (match-end 1) end (match-string 2))))))

;;; Reference Links

(defvar-local markdown-modern-render--link-definitions-cache nil
  "The buffer's reference link definitions as (TICK . ALIST), or nil.
TICK is the `buffer-chars-modified-tick' they were read at.  ALIST maps
each normalized label to its URL.  Nil until a reference link or a
definition is rendered, so other buffers never scan for definitions.")

(defconst markdown-modern-render--link-definition-regexp
  (concat "^ \\{0,3\\}\\[\\([^]^[][^][]*\\)\\]:"
          ;; The destination can be on the next line.
          "[ \t]*\n?[ \t]*"
          "\\(<[^>\n]*>\\|[^ \t\n<][^ \t\n]*\\)"
          "\\(?:[ \t]+\\(?:\"[^\"\n]*\"\\|'[^'\n]*'\\|([^)\n]*)\\)\\)?"
          "[ \t]*$")
  "Regexp for a link reference definition such as [label]: url \"title\".
Group 1 is the label and group 2 the destination.  Labels that start
with ^ are footnotes, not links.")

(defun markdown-modern-render--normalize-link-label (label)
  "Return LABEL as used to match a link to its definition."
  (downcase (string-trim (replace-regexp-in-string "[ \t\n]+" " " label))))

(defun markdown-modern-render--scan-link-definitions ()
  "Return an alist of (LABEL . URL) for the definitions in the buffer.
Scan the text: the parser reads a definition right after a list, or
after a definition with a title, as a paragraph."
  (let ((definitions nil))
    (save-excursion
      (save-restriction
        (widen)
        (goto-char (point-min))
        (while (re-search-forward markdown-modern-render--link-definition-regexp
                                  nil t)
          (let* ((pos (match-beginning 0))
                 (label (match-string-no-properties 1))
                 (url (match-string-no-properties 2))
                 (label (markdown-modern-render--normalize-link-label label)))
            ;; The first definition of a label wins.
            (unless (or (string-empty-p label)
                        (assoc label definitions)
                        (markdown-modern-ts--literal-block-at-p pos))
              (push (cons label (string-trim url "<" ">")) definitions))))))
    (nreverse definitions)))

(defun markdown-modern-render--link-definitions ()
  "Return the buffer's reference link definitions as (LABEL . URL)."
  (let ((tick (buffer-chars-modified-tick)))
    (unless (eql (car markdown-modern-render--link-definitions-cache) tick)
      (setq markdown-modern-render--link-definitions-cache
            (cons tick (markdown-modern-render--scan-link-definitions))))
    (cdr markdown-modern-render--link-definitions-cache)))

(defun markdown-modern-render--link-definition (label)
  "Return the URL that LABEL is defined as, or nil."
  (cdr (assoc (markdown-modern-render--normalize-link-label label)
              (markdown-modern-render--link-definitions))))

(defun markdown-modern-render--link-definitions-changed-p ()
  "Return non-nil if the definitions changed since they were last read.
Return nil while no reference link or definition has been rendered."
  (when-let* ((cache markdown-modern-render--link-definitions-cache))
    (not (equal (cdr cache) (markdown-modern-render--link-definitions)))))

(defconst markdown-modern-render--reference-link-types
  '(link-ref link-ref-collapsed link-shortcut)
  "Element types of reference links: [text][label], [text][] and [label].")

(defun markdown-modern-render--reference-link-target (elem)
  "Return (TEXT-START TEXT-END URL) for reference link ELEM, or nil.
Return nil when the label has no definition: then it is plain text, as
in CommonMark."
  (pcase-let ((start (markdown-modern-node-start elem))
              (`(,text-start ,text-end ,label)
               (markdown-modern-ts--reference-link-parts elem)))
    (when-let* ((url (and text-start
                          (not (string-empty-p (string-trim label)))
                          ;; The label of a definition line is not a link.
                          (not (save-excursion
                                 (goto-char start)
                                 (forward-line 0)
                                 (and (looking-at
                                       markdown-modern-render--link-definition-regexp)
                                      (= (match-beginning 1) (1+ start)))))
                          (markdown-modern-render--link-definition label))))
      (list text-start text-end url))))

(defun markdown-modern-render--reference-link (elem)
  "Render reference link ELEM when its label has a definition."
  (when-let* ((target (markdown-modern-render--reference-link-target elem)))
    (pcase-let ((`(,text-start ,text-end ,url) target))
      (markdown-modern-render--link-overlays
       (markdown-modern-node-start elem) text-start text-end
       (markdown-modern-node-end elem) url))))

(defun markdown-modern-render--link-definition-lines (start end)
  "Dim the link reference definitions from START to END."
  (let ((ov (markdown-modern-render--get-overlay start end)))
    (overlay-put ov 'face 'markdown-modern-link-url)
    (overlay-put ov 'markdown-modern-type 'link-ref-def))
  ;; Read the definitions now, so a later edit can tell when they change.
  (markdown-modern-render--link-definitions))

(defun markdown-modern-render--link-definitions-only-p (start end)
  "Return non-nil if START..END holds nothing but link definitions."
  (save-excursion
    (goto-char start)
    (forward-line 0)
    (while (and (< (point) end)
                (looking-at markdown-modern-render--link-definition-regexp))
      (goto-char (match-end 0))
      (skip-chars-forward " \t\n"))
    (>= (point) end)))

(defun markdown-modern-render--follow-link (url)
  "Follow URL to a local file, a buffer anchor, or a browser.
Resolve relative files against the Markdown file's directory.  Local
fragments may name a heading or a line, such as #L352 or #L352-L365."
  (let ((case-fold-search t))
    (cond
     ((string-prefix-p "#" url)
      (markdown-modern-render--goto-link-fragment (substring url 1)))
     ((or (string-match-p "\\`file:" url)
          (not (or (string-match-p "\\`[[:alpha:]][[:alnum:]+.-]*:" url)
                   (string-prefix-p "//" url))))
      (markdown-modern-render--follow-file-link url))
     (t (browse-url url)))))

(defun markdown-modern-render--follow-file-link (url)
  "Open local file URL in Emacs and navigate to its fragment, if present."
  (let* ((fragment-start (string-match "#" url))
         (path (if fragment-start (substring url 0 fragment-start) url))
         (fragment (and fragment-start (substring url (1+ fragment-start))))
         (base (if buffer-file-name
                   (file-name-directory buffer-file-name)
                 default-directory)))
    (when (let ((case-fold-search t)) (string-match-p "\\`file:" path))
      (let* ((parsed (url-generic-parse-url path))
             (host (url-host parsed)))
        (unless (or (null host) (string-empty-p host)
                    (string-equal (downcase host) "localhost"))
          (user-error "Not a local file URL: %s" url))
        (setq path (url-filename parsed))))
    (setq path (expand-file-name
                (decode-coding-string (url-unhex-string path) 'utf-8) base))
    (unless (file-exists-p path)
      (user-error "Link target does not exist: %s" path))
    (xref-push-marker-stack)
    (find-file path)
    (when (and fragment (not (string-empty-p fragment)))
      (markdown-modern-render--goto-link-fragment
       (decode-coding-string (url-unhex-string fragment) 'utf-8)))))

(defun markdown-modern-render--goto-link-fragment (fragment)
  "Navigate to heading or line FRAGMENT in the current buffer.
For a line range, navigate to its first line."
  (if (let ((case-fold-search nil))
        (string-match "\\`L\\([1-9][0-9]*\\)\\(?:-L[1-9][0-9]*\\)?\\'" fragment))
      (let ((line (string-to-number (match-string 1 fragment))))
        (widen)
        (goto-char (point-min))
        (unless (and (zerop (forward-line (1- line))) (bolp))
          (user-error "Line %d not found in %s" line (buffer-name))))
    (markdown-modern-render--goto-anchor fragment)))

(defun markdown-modern-render--goto-anchor (anchor)
  "Navigate to ANCHOR (heading ID) in current buffer."
  (goto-char (point-min))
  ;; Search for heading that matches anchor
  (let ((target-id (downcase (replace-regexp-in-string "[^a-z0-9-]" "" anchor))))
    (if (re-search-forward "^#\\{1,6\\} +\\(.+\\)$" nil t)
        (let ((found nil))
          (goto-char (point-min))
          (while (and (not found)
                      (re-search-forward "^#\\{1,6\\} +\\(.+\\)$" nil t))
            (let* ((heading-text (match-string 1))
                   (heading-id (downcase
                               (replace-regexp-in-string
                                "[^a-z0-9-]" ""
                                (replace-regexp-in-string " +" "-" heading-text)))))
              (when (string= heading-id target-id)
                (setq found t)
                (beginning-of-line)
                (recenter 0))))  ; Put heading at top of window
          (unless found
            (message "Anchor '%s' not found" anchor)))
      (message "No headings found"))))

(defun markdown-modern-render--follow-link-at-mouse (event)
  "Follow link at mouse EVENT position."
  (interactive "e")
  (let* ((position (event-start event))
         (window (posn-window position))
         (pos (posn-point position)))
    (when (and (windowp window) (integer-or-marker-p pos))
      (when-let* ((url (with-current-buffer (window-buffer window)
                        (get-char-property pos 'markdown-modern-url))))
        (select-window window)
        (goto-char pos)
        (markdown-modern-render--follow-link url)))))

(defun markdown-modern-render--follow-link-at-point ()
  "Follow link at point."
  (interactive)
  (let ((url (get-char-property (point) 'markdown-modern-url)))
    (when url
      (markdown-modern-render--follow-link url))))

(defvar markdown-modern-render--image-cache-dir nil
  "Directory for caching downloaded remote images.")

(defun markdown-modern-render--image-cache-dir ()
  "Return the image cache directory, creating it if needed."
  (unless markdown-modern-render--image-cache-dir
    (setq markdown-modern-render--image-cache-dir
          (expand-file-name "markdown-modern/images"
                            (or (getenv "XDG_CACHE_HOME")
                                (expand-file-name ".cache" "~")))))
  (unless (file-directory-p markdown-modern-render--image-cache-dir)
    (make-directory markdown-modern-render--image-cache-dir t))
  markdown-modern-render--image-cache-dir)

(defun markdown-modern-render--url-p (path)
  "Return non-nil if PATH is a remote URL."
  (or (string-prefix-p "http://" path)
      (string-prefix-p "https://" path)))

(defun markdown-modern-render--image-cache-path (url)
  "Return local cache file path for remote image URL."
  (let* ((hash (md5 url))
         ;; Preserve extension for image type detection
         (ext (or (file-name-extension (url-filename (url-generic-parse-url url)))
                  "png")))
    (expand-file-name (concat hash "." ext)
                      (markdown-modern-render--image-cache-dir))))

(defun markdown-modern-render--image (elem)
  "Render image element ELEM."
  (when markdown-modern-display-images
    (let ((start (markdown-modern-node-start elem))
          (end (markdown-modern-node-end elem)))
      (save-excursion
        (goto-char start)
        (when (looking-at "!\\[\\([^]]*\\)\\](\\([^)]+\\))")
          (let* ((alt-text (match-string 1))
                 (image-path (match-string 2))
                 (full-path (markdown-modern-render--resolve-image-path image-path)))
            (cond
             ;; Local file exists - display directly
             ((and full-path
                   (not (markdown-modern-render--url-p image-path))
                   (file-exists-p full-path))
              (markdown-modern-render--display-image start end full-path alt-text image-path))
             ;; Remote URL - check cache or fetch async
             ((and full-path (markdown-modern-render--url-p image-path))
              (let ((cache-file (markdown-modern-render--image-cache-path image-path)))
                (if (and (file-exists-p cache-file)
                         (> (file-attribute-size (file-attributes cache-file)) 0))
                    ;; Already cached (non-empty): reuse, never re-fetch on re-render
                    (markdown-modern-render--display-image start end cache-file alt-text image-path)
                  ;; Show placeholder and fetch async
                  (markdown-modern-render--image-placeholder start end alt-text image-path)
                  (markdown-modern-render--fetch-image-async
                   image-path cache-file
                   (current-buffer) start end alt-text))))
             ;; Not found
             (t
              (markdown-modern-render--image-placeholder start end alt-text image-path)))))))))

(defun markdown-modern-render--display-image (start end file-path alt-text orig-path)
  "Display image from FILE-PATH as overlay from START to END."
  (let* ((image (create-image file-path nil nil
                              :max-width markdown-modern-image-max-width
                              :max-height markdown-modern-image-max-height))
         (ov (markdown-modern-render--get-overlay start end)))
    (overlay-put ov 'display image)
    (overlay-put ov 'help-echo (format "%s\n%s" alt-text orig-path))
    (overlay-put ov 'markdown-modern-type 'image)))

(defun markdown-modern-render--image-placeholder (start end alt-text image-path)
  "Show a placeholder overlay from START to END for ALT-TEXT and IMAGE-PATH."
  (let ((ov (markdown-modern-render--get-overlay start end)))
    (overlay-put ov 'display
                 (propertize (format "[Image: %s]" (or alt-text image-path))
                            'face 'markdown-modern-image-alt))
    (overlay-put ov 'markdown-modern-type 'image-placeholder)))

(defun markdown-modern-render--fetch-image-async (url cache-file buffer start end alt-text)
  "Fetch image from URL asynchronously, cache to CACHE-FILE, then display.
The image replaces the placeholder overlay between START and END in BUFFER;
ALT-TEXT is used for the tooltip."
  (require 'url)
  (url-retrieve
   url
   (lambda (status)
     (unwind-protect
         (if (plist-get status :error)
             (message "markdown-modern: Failed to fetch image: %s" url)
           ;; Skip HTTP headers
           (goto-char (point-min))
           (when (re-search-forward "\r?\n\r?\n" nil t)
             ;; Write binary data directly to cache file
             (let ((body-start (point))
                   (coding-system-for-write 'binary))
               (set-buffer-multibyte nil)
               (write-region body-start (point-max) cache-file nil 'silent))
             ;; Update the overlay in the original buffer
             (when (and (file-exists-p cache-file)
                        (> (file-attribute-size (file-attributes cache-file)) 0)
                        (buffer-live-p buffer))
               (with-current-buffer buffer
                 ;; Find and replace the placeholder overlay
                 (dolist (ov (overlays-in start end))
                   (when (eq (overlay-get ov 'markdown-modern-type) 'image-placeholder)
                     (let ((image (create-image cache-file nil nil
                                                :max-width markdown-modern-image-max-width
                                                :max-height markdown-modern-image-max-height)))
                       (overlay-put ov 'display image)
                       (overlay-put ov 'help-echo (format "%s\n%s" alt-text url))
                       (overlay-put ov 'markdown-modern-type 'image))))))))
       (kill-buffer)))
   nil t t))

(defun markdown-modern-render--resolve-image-path (path)
  "Resolve image PATH relative to current buffer's directory."
  (if (or (string-prefix-p "http://" path)
          (string-prefix-p "https://" path)
          (file-name-absolute-p path))
      path
    (when buffer-file-name
      (expand-file-name path (file-name-directory buffer-file-name)))))

(defun markdown-modern-render--autolink (elem)
  "Render autolink element ELEM."
  (let ((start (markdown-modern-node-start elem))
        (end (markdown-modern-node-end elem)))
    (save-excursion
      (goto-char start)
      (when (looking-at "<\\([^>]+\\)>")
        (let ((url (match-string 1)))
          ;; Hide < >
          (let ((ov (markdown-modern-render--get-overlay start (1+ start))))
            (overlay-put ov 'display ""))
          (let ((ov (markdown-modern-render--get-overlay (1- end) end)))
            (overlay-put ov 'display ""))
          ;; Style the URL
          (let ((ov (markdown-modern-render--get-overlay (1+ start) (1- end))))
            (overlay-put ov 'face 'markdown-modern-link)
            (overlay-put ov 'mouse-face 'highlight)
            (overlay-put ov 'help-echo url)
            (overlay-put ov 'markdown-modern-url url)
            (overlay-put ov 'follow-link t)
            (overlay-put ov 'keymap markdown-modern-render--link-keymap)))))))

;;; Block Element Rendering

(defun markdown-modern-render--code-block (elem)
  "Render fenced code block element ELEM.
Uses :extend t on face to extend background to window edge.
Dispatches to mermaid renderer for mermaid code blocks."
  (let* ((start (markdown-modern-node-start elem))
         (end (markdown-modern-node-end elem))
         (language (or (plist-get (markdown-modern-node-properties elem) :language)
                       (markdown-modern-node-language elem)))
         ;; Also detect language from buffer text if not in properties
         (detected-lang (or language
                            (save-excursion
                              (goto-char start)
                              (when (looking-at "[ \t]*\\(?:```\\|~~~\\)\\([a-zA-Z0-9_+-]*\\)")
                                (match-string-no-properties 1))))))
    (if (and (stringp detected-lang)
             (string-equal (downcase detected-lang) "mermaid"))
        ;; Mermaid diagram
        (markdown-modern-render--mermaid elem)
      ;; Regular code block
      (save-excursion
        (goto-char start)
        ;; Match opening fence - allow up to 3 spaces indent per CommonMark spec
        ;; Note: Use \r? to handle Windows CRLF line endings
        (when (looking-at "\\([ \t]*\\)\\(```\\|~~~\\)\\([a-zA-Z0-9_+-]*\\)?[ \t]*\r?$")
        (let* ((fence-line-end (line-end-position))
               ;; Get language - strip text properties that might interfere with display
               (raw-lang (or language (match-string 3) ""))
               (_lang (if (stringp raw-lang)
                          (substring-no-properties raw-lang)
                        ""))
               (content-start (1+ fence-line-end))  ; Start of next line
               (content-end (save-excursion
                              (goto-char end)
                              ;; Search backward from end for closing fence
                              ;; Use fence-line-end as limit to not find opening fence
                              (if (re-search-backward "^[ \t]*\\(```\\|~~~\\)[ \t]*\r?$" fence-line-end t)
                                  (match-beginning 0)
                                end)))
               (closing-fence-start content-end))

          ;; Hide opening fence line but preserve the newline
          ;; This prevents the previous line from merging with code content
          (let ((ov (markdown-modern-render--get-overlay start fence-line-end)))
            (overlay-put ov 'markdown-modern-type 'code-fence)
            (overlay-put ov 'priority 100)
            (overlay-put ov 'display ""))

          ;; Apply background per-line, starting at bol so the face
          ;; extends under the line-prefix margin area
          (when (< content-start content-end)
            (save-excursion
              (goto-char content-start)
              (while (< (point) content-end)
                (let* ((bol (line-beginning-position))
                       (eol (line-end-position))
                       (line-end (min (1+ eol) content-end)))
                  (let ((ov (markdown-modern-render--get-overlay bol line-end)))
                    (overlay-put ov 'face 'markdown-modern-code-block)
                    (overlay-put ov 'markdown-modern-type 'code-block-content)
                    (overlay-put ov 'priority 10)))
                (forward-line 1))))

          ;; Syntax-highlight the content on top of the background.
          (when (and markdown-modern-code-block-syntax-highlight
                     (stringp detected-lang)
                     (> (length detected-lang) 0)
                     (< content-start content-end))
            (markdown-modern-render--highlight-code
             content-start content-end detected-lang))

          ;; Hide closing fence, but preserve its newline (cover only the fence
          ;; text, not the line break) so it renders as a blank line -- exactly
          ;; like the opening fence above.  Consuming the newline (covering up to
          ;; END) would drop the whole line, so the block would be one line
          ;; shorter than its revealed source and the text below would shift up
          ;; by a line when the fence is revealed at point.
          (when (< closing-fence-start end)
            (let* ((closing-fence-eol (save-excursion
                                        (goto-char closing-fence-start)
                                        (line-end-position)))
                   (ov (markdown-modern-render--get-overlay
                        closing-fence-start closing-fence-eol)))
              (overlay-put ov 'display "")
              (overlay-put ov 'markdown-modern-type 'code-fence)
              (overlay-put ov 'priority 100)))))))))

(defun markdown-modern-render--indented-code-block (elem)
  "Render indented code block ELEM with the code block background.
The indentation stays, so revealing the block moves no text."
  (let ((end (save-excursion
               ;; The block can take in the blank lines after it.
               (goto-char (markdown-modern-node-end elem))
               (skip-chars-backward " \t\r\n" (markdown-modern-node-start elem))
               (line-end-position))))
    (save-excursion
      (goto-char (markdown-modern-node-start elem))
      (beginning-of-line)
      (while (< (point) end)
        (let ((ov (markdown-modern-render--get-overlay
                   (point) (min (1+ (line-end-position)) (1+ end)))))
          (overlay-put ov 'face 'markdown-modern-code-block)
          (overlay-put ov 'markdown-modern-type 'code-block-content)
          (overlay-put ov 'priority 10))
        (forward-line 1)))))

(defun markdown-modern-render--highlight-code (start end language)
  "Apply syntax highlighting to code from START to END for LANGUAGE."
  (let* ((mode (markdown-modern-render--language-to-mode language))
         (text (buffer-substring-no-properties start end))
         (ranges nil))
    (when mode
      ;; Fontify a copy in a temp buffer and collect (offset end-offset face)
      ;; ranges -- do NOT create overlays here, this is the wrong buffer.
      (with-temp-buffer
        (insert text)
        ;; Some modes report their set-up, as sh-mode does its shell.  That
        ;; would show in the echo area on every render.
        (let ((inhibit-message t)
              (message-log-max nil))
          (delay-mode-hooks
            (condition-case nil
                (funcall mode)
              (error nil))))
        (font-lock-ensure)
        (let ((pos (point-min)))
          (while (< pos (point-max))
            (let ((next-change (or (next-single-property-change pos 'face)
                                   (point-max)))
                  (face (get-text-property pos 'face)))
              (when face
                (push (list (1- pos) (1- next-change) face) ranges))
              (setq pos next-change)))))
      ;; Create the highlight overlays in the *source* buffer.
      (dolist (r (nreverse ranges))
        (let ((ov (markdown-modern-render--get-overlay
                   (+ start (nth 0 r)) (+ start (nth 1 r)))))
          (overlay-put ov 'face (nth 2 r))
          (overlay-put ov 'markdown-modern-type 'code-highlight)
          ;; Above the background overlay (priority 10) so token foreground
          ;; colours win.
          (overlay-put ov 'priority 20))))))

(defconst markdown-modern-render--language-mode-alist
  '(("elisp" . emacs-lisp-mode)
    ("emacs-lisp" . emacs-lisp-mode)
    ("python" . python-mode)
    ("py" . python-mode)
    ("javascript" . js-mode)
    ("js" . js-mode)
    ("typescript" . typescript-ts-mode)
    ("ts" . typescript-ts-mode)
    ("rust" . rust-ts-mode)
    ("go" . go-ts-mode)
    ("golang" . go-ts-mode)
    ("c" . c-mode)
    ("cpp" . c++-mode)
    ("c++" . c++-mode)
    ("java" . java-mode)
    ("ruby" . ruby-mode)
    ("rb" . ruby-mode)
    ("shell" . sh-mode)
    ("bash" . sh-mode)
    ("sh" . sh-mode)
    ("zsh" . sh-mode)
    ("json" . js-mode)
    ("yaml" . yaml-mode)
    ("yml" . yaml-mode)
    ("html" . html-mode)
    ("css" . css-mode)
    ("sql" . sql-mode)
    ("xml" . xml-mode)
    ("lisp" . lisp-mode)
    ("clojure" . clojure-mode)
    ("clj" . clojure-mode)
    ("haskell" . haskell-mode)
    ("hs" . haskell-mode)
    ("ocaml" . tuareg-mode)
    ("ml" . tuareg-mode)
    ("lua" . lua-mode)
    ("perl" . perl-mode)
    ("php" . php-mode)
    ("r" . ess-r-mode)
    ("scala" . scala-mode)
    ("swift" . swift-mode)
    ("kotlin" . kotlin-mode)
    ("objc" . objc-mode)
    ("objective-c" . objc-mode)
    ("diff" . diff-mode)
    ("makefile" . makefile-mode)
    ("make" . makefile-mode)
    ("dockerfile" . dockerfile-mode)
    ("docker" . dockerfile-mode)
    ("toml" . toml-mode)
    ("ini" . conf-mode)
    ("conf" . conf-mode)
    ("tex" . latex-mode)
    ("latex" . latex-mode))
  "Alist mapping language identifiers to Emacs major modes.")

(defun markdown-modern-render--language-to-mode (language)
  "Get Emacs major mode for LANGUAGE identifier."
  (let* ((lang-lower (downcase language))
         (mode (cdr (assoc lang-lower markdown-modern-render--language-mode-alist))))
    (when (and mode (fboundp mode))
      mode)))

(defun markdown-modern-render--blockquote (elem)
  "Render blockquote element ELEM.
Uses simple styling that works well with `visual-line-mode' wrapping.
Also handles list items inside blockquotes."
  (let ((start (markdown-modern-node-start elem))
        (end (markdown-modern-node-end elem))
        ;; Get the base indentation from the buffer's line-prefix
        (base-indent (or (and (boundp 'markdown-modern-left-margin)
                              (make-string markdown-modern-left-margin ?\s))
                         "")))
    ;; Process each line
    (save-excursion
      (goto-char start)
      (while (< (point) end)
        (when (looking-at "^\\(>+\\)[ \t]?")
          (let* ((marker-start (match-beginning 1))
                 (marker-end (match-end 0))
                 (level (length (match-string 1)))
                 (eol (line-end-position))
                 ;; Build the prefix string for the blockquote bar
                 (bar-str (propertize (concat (make-string level markdown-modern-render--blockquote-char) " ")
                                      'face 'markdown-modern-blockquote-marker))
                 ;; Full wrap prefix includes base indentation
                 (full-bar-str (concat base-indent bar-str)))
            ;; Replace > markers with styled block character
            (let ((ov (markdown-modern-render--get-overlay marker-start marker-end)))
              (overlay-put ov 'display bar-str)
              (overlay-put ov 'markdown-modern-type 'quote-marker))
            ;; Check if this line has a list item inside the blockquote
            (when (< marker-end eol)
              (goto-char marker-end)
              (cond
               ;; Unordered list item: > - item or > * item
               ((looking-at "\\([-*+]\\)[ \t]+")
                (let* ((list-marker-start (match-beginning 1))
                       (list-marker-end (match-end 1))
                       (content-start (match-end 0))
                       (bullet (nth 0 markdown-modern-render--bullet-chars))
                       ;; Wrap prefix: base indent + bar + space for bullet alignment
                       (wrap-str (concat full-bar-str "  ")))
                  ;; Replace - with bullet
                  (let ((ov (markdown-modern-render--get-overlay list-marker-start list-marker-end)))
                    (overlay-put ov 'display (propertize (string bullet)
                                                         'face 'markdown-modern-list-bullet))
                    (overlay-put ov 'markdown-modern-type 'list-marker))
                  ;; Apply face to content with wrap-prefix for line continuation
                  (let ((ov (markdown-modern-render--get-overlay content-start eol)))
                    (overlay-put ov 'face 'markdown-modern-blockquote)
                    (overlay-put ov 'wrap-prefix wrap-str)
                    (overlay-put ov 'markdown-modern-type 'blockquote-list-content))))
               ;; Ordered list item: > 1. item
               ((looking-at "\\([0-9]+\\)[.)][ \t]+")
                (let* ((num-start (match-beginning 1))
                       (num-end (match-end 0))
                       (content-start (match-end 0))
                       ;; Wrap prefix: base indent + bar + space for number alignment
                       (wrap-str (concat full-bar-str "   ")))
                  ;; Style the number
                  (let ((ov (markdown-modern-render--get-overlay num-start num-end)))
                    (overlay-put ov 'face 'markdown-modern-list-number)
                    (overlay-put ov 'markdown-modern-type 'list-marker))
                  ;; Apply face to content with wrap-prefix
                  (let ((ov (markdown-modern-render--get-overlay content-start eol)))
                    (overlay-put ov 'face 'markdown-modern-blockquote)
                    (overlay-put ov 'wrap-prefix wrap-str)
                    (overlay-put ov 'markdown-modern-type 'blockquote-list-content))))
               ;; Regular blockquote content (no list)
               (t
                (let ((ov (markdown-modern-render--get-overlay marker-end eol)))
                  (overlay-put ov 'face 'markdown-modern-blockquote)
                  ;; Wrap prefix shows bar on continuation lines
                  (overlay-put ov 'wrap-prefix full-bar-str)
                  (overlay-put ov 'markdown-modern-type 'blockquote-content)))))))
        (forward-line 1)))))

(defun markdown-modern-render--list (elem)
  "Render list element ELEM."
  ;; Lists are containers, render children
  (dolist (child (markdown-modern-ts--children elem))
    (markdown-modern-render--render-element child)))

(defun markdown-modern-render--list-marker (start end content-start char face)
  "Display CHAR in FACE, centred in the marker slot START..CONTENT-START.
END is the end of the source marker, before its trailing whitespace.
Return its overlay.  Keep the gap separate so checkbox commands still
recognize only the checkbox itself as an interactive widget."
  (let* ((glyph (propertize (string char) 'face face))
         (columns (save-excursion
                    (goto-char end)
                    (let ((column (current-column)))
                      (goto-char content-start)
                      (1+ (- (current-column) column)))))
         (metrics
          (when (display-graphic-p)
            ;; Measure redisplay's result, including fallback fonts and buffer
            ;; face remapping.  `font-at' ignores text scaling; Emacs 30's
            ;; `string-pixel-width' ignores buffer face remapping.
            (let ((remapping face-remapping-alist))
              (with-temp-buffer
                (setq-local face-remapping-alist remapping
                            display-line-numbers nil
                            line-prefix nil
                            wrap-prefix nil)
                (insert glyph)
                (let ((glyph-width (car (buffer-text-pixel-size nil nil t))))
                  (erase-buffer)
                  (insert (propertize (make-string columns ?\s) 'face 'fixed-pitch))
                  (cons glyph-width (car (buffer-text-pixel-size nil nil t))))))))
         (display
          (if metrics
              (let* ((padding (max 0 (- (cdr metrics) (car metrics))))
                     (left (/ padding 2)))
                (concat (propertize " " 'display `(space :width (,left)))
                        glyph
                        (propertize " " 'display `(space :width (,(- padding left))))))
            (concat glyph (make-string (1- columns) ?\s))))
         (ov (markdown-modern-render--get-overlay start end)))
    ;; `before-string' allows the padding's display properties to take effect;
    ;; display strings do not support recursive display specifications.
    (overlay-put ov 'display "")
    (overlay-put ov 'before-string display)
    (let ((gap (markdown-modern-render--get-overlay end content-start)))
      (overlay-put gap 'display "")
      (overlay-put gap 'markdown-modern-type 'list-marker-gap))
    ov))

(defun markdown-modern-render--blank-as-wide-as (text)
  "Return blank space as wide as TEXT is shown in this buffer.
A graphical frame measures pixels: in a proportional font a space is
narrower than a digit."
  (if (display-graphic-p)
      (let ((remapping face-remapping-alist))
        (with-temp-buffer
          (setq-local face-remapping-alist remapping
                      display-line-numbers nil
                      line-prefix nil
                      wrap-prefix nil)
          (insert text)
          (propertize " " 'display
                      `(space :width (,(car (buffer-text-pixel-size nil nil t)))))))
    (make-string (string-width text) ?\s)))

(defun markdown-modern-render--list-depth (elem indent)
  "Return how many lists list item ELEM is nested in, 0 at the top level.
Count the lists in the parse tree: the indent alone does not tell the level,
as nested items may be indented two or four spaces.  Without a parse tree,
assume two spaces of INDENT per level."
  (if-let* ((node (markdown-modern-node-treesit-node elem)))
      (let ((depth -1))
        (while node
          (when (equal (treesit-node-type node) "list")
            (setq depth (1+ depth)))
          (setq node (treesit-node-parent node)))
        (max 0 depth))
    (/ (length indent) 2)))

(defun markdown-modern-render--list-item (elem)
  "Render list item element ELEM.
Includes `wrap-prefix' for proper line continuation."
  (let ((start (save-excursion
                 ;; When a parent item's text starts at column 2 and its
                 ;; children are indented 4 spaces, the grammar puts the extra
                 ;; indent into the first child's node.  Its marker comes after.
                 (goto-char (markdown-modern-node-start elem))
                 (skip-chars-forward " \t")
                 (point)))
        ;; The item's text can go on over several source lines.  Wrapped
        ;; lines anywhere in it line up with the text, not the marker.
        (text-end (or (cl-some (lambda (child)
                                 (and (eq (markdown-modern-node-type child) 'paragraph)
                                      (markdown-modern-node-end child)))
                               (markdown-modern-ts--children elem))
                      0))
        ;; Get the base indentation from the buffer's line-prefix
        (base-indent (or (and (boundp 'markdown-modern-left-margin)
                              (make-string markdown-modern-left-margin ?\s))
                         "")))
    ;; A nested item starts at its marker, after the indent.  Match from the
    ;; line start, and only when the marker found there is this item's own.
    (save-excursion
      (goto-char start)
      (forward-line 0)
      (cond
       ;; Task list item
       ((and (looking-at "^\\([ \t]*\\)\\([-*+]\\)[ \t]+\\(\\[[ xX]\\]\\)[ \t]+")
             (= (match-beginning 2) start))
        (let* ((indent (match-string 1))
               (marker-start (match-beginning 2))
               (checkbox-start (match-beginning 3))
               (checkbox-end (match-end 3))
               (content-start (match-end 0))
               (checkbox-text (match-string 3))
               (is-checked (string-match-p "[xX]" checkbox-text))
               (_level (/ (length indent) 2))
               (content-end (max (line-end-position) text-end))
               ;; Wrap prefix: base indent + list indent + space for checkbox alignment
               (wrap-str (concat base-indent indent
                                 (propertize "  " 'face 'fixed-pitch))))
          ;; Hide list marker
          (let ((ov (markdown-modern-render--get-overlay marker-start checkbox-start)))
            (overlay-put ov 'display "")
            (overlay-put ov 'markdown-modern-type 'list-marker))
          ;; Render checkbox
          (let ((ov (markdown-modern-render--list-marker
                     checkbox-start checkbox-end content-start
                     (cdr (assq (if is-checked 'checked 'unchecked)
                                markdown-modern-render--checkbox-chars))
                     (if is-checked 'markdown-modern-task-checked
                       'markdown-modern-task-unchecked))))
            (overlay-put ov 'markdown-modern-type 'checkbox)
            (overlay-put ov 'markdown-modern-checkbox-state (if is-checked 'checked 'unchecked)))
          ;; Use the same font for the marker and gap as ordinary bullets.
          (let ((ov (markdown-modern-render--get-overlay checkbox-start content-start)))
            (overlay-put ov 'face 'fixed-pitch)
            (overlay-put ov 'markdown-modern-type 'list-marker-slot))
          ;; Add wrap-prefix to content
          (when (< content-start content-end)
            (let ((ov (markdown-modern-render--get-overlay content-start content-end)))
              (overlay-put ov 'wrap-prefix wrap-str)
              (overlay-put ov 'markdown-modern-type 'list-content)))
          (markdown-modern-render--list-continuation-lines elem start wrap-str)))
       ;; Unordered list item
       ((and (looking-at "^\\([ \t]*\\)\\([-*+]\\)[ \t]+")
             (= (match-beginning 2) start))
        (let* ((indent (match-string 1))
               (marker-start (match-beginning 2))
               (marker-end (match-end 2))
               (content-start (match-end 0))
               (level (markdown-modern-render--list-depth elem indent))
               (bullet (nth (mod level (length markdown-modern-render--bullet-chars))
                           markdown-modern-render--bullet-chars))
               (content-end (max (line-end-position) text-end))
               ;; Wrap prefix: base indent + list indent + space for bullet alignment
               (wrap-str (concat base-indent indent
                                 (propertize "  " 'face 'fixed-pitch))))
          ;; Replace marker with bullet
          (let ((ov (markdown-modern-render--list-marker
                     marker-start marker-end content-start bullet
                     'markdown-modern-list-bullet)))
            (overlay-put ov 'markdown-modern-type 'list-marker))
          ;; Keep the source marker and gap monospaced on reveal: together
          ;; they occupy the same width as the padded marker above.
          (let ((ov (markdown-modern-render--get-overlay marker-start content-start)))
            (overlay-put ov 'face 'fixed-pitch)
            (overlay-put ov 'markdown-modern-type 'list-marker-slot))
          ;; Add wrap-prefix to content
          (when (< content-start content-end)
            (let ((ov (markdown-modern-render--get-overlay content-start content-end)))
              (overlay-put ov 'wrap-prefix wrap-str)
              (overlay-put ov 'markdown-modern-type 'list-content)))
          (markdown-modern-render--list-continuation-lines elem start wrap-str)))
       ;; Ordered list item
       ((and (looking-at "^\\([ \t]*\\)\\([0-9]+\\)\\([.):]\\)[ \t]+")
             (= (match-beginning 2) start))
        (let* ((indent (match-string 1))
               (marker-start (match-beginning 2))
               (marker-end (match-end 3))
               (content-start (match-end 0))
               (content-end (max (line-end-position) text-end))
               ;; Wrap prefix: base indent + list indent + space as wide as
               ;; the styled number and the gap after it.
               (wrap-str (concat base-indent indent
                                 (markdown-modern-render--blank-as-wide-as
                                  (concat (propertize (buffer-substring-no-properties
                                                       marker-start marker-end)
                                                      'face 'markdown-modern-list-number)
                                          (buffer-substring-no-properties
                                           marker-end content-start))))))
          ;; Style number
          (let ((ov (markdown-modern-render--get-overlay marker-start marker-end)))
            (overlay-put ov 'face 'markdown-modern-list-number)
            (overlay-put ov 'markdown-modern-type 'list-marker))
          ;; Add wrap-prefix to content
          (when (< content-start content-end)
            (let ((ov (markdown-modern-render--get-overlay content-start content-end)))
              (overlay-put ov 'wrap-prefix wrap-str)
              (overlay-put ov 'markdown-modern-type 'list-content)))
          (markdown-modern-render--list-continuation-lines elem start wrap-str)))))))

(defun markdown-modern-render--list-continuation-lines (elem marker-start prefix)
  "Line up the later source lines of list item ELEM with its text.
MARKER-START is the position of the item's marker.  Each line of the item's
own paragraphs after the first shows PREFIX, the item's `wrap-prefix', in
place of its indentation.  The indentation is in the buffer's font, which
is proportional under `variable-pitch-mode', so it never matched the marker.
Lines of nested items are left to those items."
  (let ((first-line (save-excursion (goto-char marker-start)
                                    (line-beginning-position))))
    (dolist (child (markdown-modern-ts--children elem))
      (when (eq (markdown-modern-node-type child) 'paragraph)
        (let ((end (markdown-modern-node-end child)))
          (save-excursion
            (goto-char (markdown-modern-node-start child))
            (beginning-of-line)
            (when (= (point) first-line)
              (forward-line 1))
            (while (and (< (point) end) (not (eobp)))
              (let ((bol (point)))
                (skip-chars-forward " \t" (line-end-position))
                ;; The paragraph can end after the indentation of the line
                ;; that follows it, such as a nested item's.
                (when (and (< (point) end) (not (eolp)))
                  (let ((ov (markdown-modern-render--get-overlay
                             bol (if (> (point) bol) (point) (1+ bol)))))
                    (when (> (point) bol)
                      (overlay-put ov 'display ""))
                    (overlay-put ov 'line-prefix prefix)
                    (overlay-put ov 'markdown-modern-type 'list-continuation))))
              (forward-line 1))))))))

(defun markdown-modern-render--hr (elem)
  "Render horizontal rule element ELEM.
In a graphical frame the rule is a line across the text area, so it never
wraps, whatever the window width or text size.  A terminal shows a row of
`markdown-modern-render--hr-char' that fits the window."
  (let ((ov (markdown-modern-render--get-overlay
             (markdown-modern-node-start elem) (markdown-modern-node-end elem))))
    (if (display-graphic-p)
        (progn
          (overlay-put ov 'display '(space :align-to (- right 1)))
          (overlay-put ov 'face '(:inherit markdown-modern-hr :strike-through t)))
      (overlay-put ov 'display
                   (propertize (make-string (markdown-modern-render--hr-width)
                                            markdown-modern-render--hr-char)
                               'face 'markdown-modern-hr)))
    (overlay-put ov 'markdown-modern-type 'hr)))

(defun markdown-modern-render--hr-width ()
  "Return how many characters a rule takes in a terminal.
That is the reading width, or less to fit the window."
  (let ((win (get-buffer-window (current-buffer)))
        (width (or (bound-and-true-p markdown-modern-text-width) 80)))
    (max 3 (if win
               (min width (- (window-body-width win)
                             (or (bound-and-true-p markdown-modern-left-margin) 0)
                             1))
             width))))

(defun markdown-modern-render--process-cell-text (text base-face)
  "Process TEXT for inline formatting like **bold**, with BASE-FACE as default."
  (let ((result (propertize text 'face base-face)))
    ;; Process bold **text** -> text with bold added
    (while (string-match "\\*\\*\\([^*]+\\)\\*\\*" result)
      (let* ((bold-text (match-string 1 result))
             (styled (propertize bold-text 'face (list :inherit base-face :weight 'bold))))
        (setq result (replace-match styled t t result))))
    result))

(defun markdown-modern-render--unescaped-pipes (string)
  "Return the indexes of the `|' characters in STRING that are not escaped.
A pipe after an odd number of backslashes is cell text, not a border."
  (let ((pipes nil)
        (i 0))
    (while (< i (length string))
      (pcase (aref string i)
        (?\\ (setq i (1+ i)))
        (?| (push i pipes)))
      (setq i (1+ i)))
    (nreverse pipes)))

(defun markdown-modern-render--table-parse-row (line)
  "Parse LINE into list of cell contents (without | delimiters)."
  (when (string-match "^[ \t]*|\\(.*\\)|[ \t]*$" line)
    (let ((inner (match-string 1 line))
          (cells nil)
          (cell-start 0))
      (dolist (pipe (markdown-modern-render--unescaped-pipes inner))
        (push (substring inner cell-start pipe) cells)
        (setq cell-start (1+ pipe)))
      (nreverse (cons (substring inner cell-start) cells)))))

(defun markdown-modern-render--strip-markdown (text)
  "Strip markdown formatting markers from TEXT."
  (let ((result text))
    (setq result (string-replace "**" "" result))
    (setq result (string-replace "__" "" result))
    (setq result (string-replace "`" "" result))
    result))

(defcustom markdown-modern-table-max-width nil
  "Maximum total width for rendered tables.
If nil, tables fit the narrowest window that shows the buffer, less its
margins and line numbers."
  :type '(choice (const :tag "Auto (window width)" nil)
                 (integer :tag "Fixed width"))
  :group 'markdown-modern)

(defcustom markdown-modern-table-min-column-width 8
  "Preferred smallest width, in characters, for a table column.
When a table is too wide for the window, its columns are narrowed to fit, down
to this width.  Cells whose content does not fit wrap onto multiple lines (see
`markdown-modern-render--table-format-row').  A column whose natural content is
narrower keeps its natural width.  When even that is too wide, as in a narrow
window, every column can go down to its widest character."
  :type 'integer
  :group 'markdown-modern)

(defcustom markdown-modern-table-max-cell-lines nil
  "Maximum number of wrapped lines a single rendered table cell may occupy.
When nil, a cell wraps to as many lines as its content needs.  When a number,
content beyond that many lines is truncated and the last line ends with `…'."
  :type '(choice (const :tag "Unlimited" nil)
                 (integer :tag "Maximum lines"))
  :group 'markdown-modern)

(defcustom markdown-modern-table-ascii-punctuation nil
  "When non-nil, fold wide punctuation glyphs to ASCII inside table cells.
Some fonts draw glyphs such as the em-dash from a proportional fallback font
that is wider than one monospace cell.  In a terminal, where the box layout
assumes one cell per character, that misaligns the column borders.  A
graphical display measures such text and lines the borders up by itself.
Enabling this substitutes those glyphs with ASCII equivalents from
`markdown-modern-table-glyph-substitutions' for the rendered table only --
the buffer text, the row you are editing, and prose elsewhere are untouched."
  :type 'boolean
  :group 'markdown-modern)

(defcustom markdown-modern-table-glyph-substitutions
  '((?— . "--") (?– . "-") (?― . "--")
    (?→ . "->") (?← . "<-") (?↔ . "<->") (?⇒ . "=>") (?⇐ . "<=")
    (?… . "...") (?• . "*") (?× . "x"))
  "Alist of (CHAR . REPLACEMENT) applied to table cells.
Only used when `markdown-modern-table-ascii-punctuation' is non-nil."
  :type '(alist :key-type character :value-type string)
  :group 'markdown-modern)

(defun markdown-modern-render--table-cell-content (cell)
  "Return CELL's display text: markdown stripped, then optionally ASCII-folded.
Folding (per `markdown-modern-table-glyph-substitutions') happens only when
`markdown-modern-table-ascii-punctuation' is non-nil.  Used by both the column
width calculation and the row formatter so they always agree."
  (let ((s (markdown-modern-render--strip-markdown (string-trim cell))))
    (if markdown-modern-table-ascii-punctuation
        (mapconcat (lambda (ch)
                     (let ((sub (assq ch markdown-modern-table-glyph-substitutions)))
                       (if sub (cdr sub) (char-to-string ch))))
                   s "")
      s)))

(defun markdown-modern-render--table-char-pixel-width (&optional window)
  "Approximate on-screen pixel width of one fixed-pitch table character.
Measure it in WINDOW, by default a window that shows the current buffer.
Used only to size tables to the window (see
`markdown-modern-render--table-display-width').  A terminal draws every
character in one column, so there it is 1.  On a graphical display,
`window-font-width' reports the nominal width and ignores a
`text-scale-mode' zoom, so multiply by the text-scale factor.  This rounds
up (so the table is sized a touch narrow), which is the safe direction: it
never wraps.  Falls back to the frame's character width when no window/font
info is available."
  (let ((window (or window (get-buffer-window (current-buffer)))))
    (if (not (display-graphic-p (if window (window-frame window) (selected-frame))))
        1
      (let ((base (or (ignore-errors
                        (window-font-width window 'markdown-modern-table))
                      (ignore-errors (window-font-width nil 'markdown-modern-table))
                      (and (fboundp 'frame-char-width) (frame-char-width))
                      8))
            (scale (if (and (boundp 'text-scale-mode-amount)
                            (boundp 'text-scale-mode-step)
                            (numberp text-scale-mode-amount)
                            (not (zerop text-scale-mode-amount)))
                       (expt text-scale-mode-step text-scale-mode-amount)
                     1)))
        (max 1 (ceiling (* base scale)))))))

(defun markdown-modern-render--line-numbers-px (window)
  "Return the pixel width WINDOW's line numbers can take, or 0 without them.
Emacs sizes line numbers by the largest one in view, so they grow by a
column when the window scrolls past line 99.  Text and tables fitted to the
rest of the window would then wrap, so allow for the largest line number in
the buffer instead.  Call it with WINDOW's buffer current."
  (if (not display-line-numbers)
      0
    (let* ((largest (max (+ (line-number-at-pos (point-max) display-line-numbers-widen)
                            (max 0 display-line-numbers-offset))
                         ;; Relative numbers go up to the window height.
                         (window-body-height window)))
           ;; The digits, and a column of padding on each side.
           (columns (+ 2 (max (length (number-to-string largest))
                              (if (natnump display-line-numbers-width)
                                  display-line-numbers-width
                                0)))))
      (if (not (display-graphic-p (window-frame window)))
          columns
        ;; Measure the numbers in view, in their font, and scale that to the
        ;; columns the largest one needs.
        (let* ((shown (if (eq window (selected-window))
                          (cons (line-number-display-width)
                                (line-number-display-width t))
                        (with-selected-window window
                          (cons (line-number-display-width)
                                (line-number-display-width t))))))
          (if (> (cdr shown) 0)
              (ceiling (* (cdr shown) columns) (+ 2 (car shown)))
            (* columns (frame-char-width (window-frame window)))))))))

(defvar-local markdown-modern-render--table-display-width nil
  "The table width, in columns, that tables in this buffer were drawn for.
nil until a table is drawn.  See `markdown-modern-render--table-display-width'.")

(defun markdown-modern-render--table-window-width (window)
  "Return how many fixed-pitch table columns fit in WINDOW.
That is WINDOW's text area less its line numbers, divided by the pixel width
of a table character, so it holds under `variable-pitch-mode' too, where the
table font differs from the buffer's.  Room is kept for the left-margin
`line-prefix' that tables inherit, and one column on the right edge."
  (let* ((char-px (markdown-modern-render--table-char-pixel-width window))
         (numbers-px (markdown-modern-render--line-numbers-px window))
         (cols (/ (- (window-body-width window t) numbers-px) char-px))
         ;; The table inherits the buffer's left-margin `line-prefix'
         ;; uniformly (so multi-line cells stay aligned), so reserve room
         ;; for it.  Counting the margin as that many table columns
         ;; slightly over-reserves (the margin font is usually narrower),
         ;; which is the safe direction -- the table never wraps.
         (margin (or (bound-and-true-p markdown-modern-left-margin) 0)))
    (max 1 (- cols margin 1))))

(defun markdown-modern-render--table-display-width ()
  "Available width for tables, in fixed-pitch character columns.
Every window that shows the buffer shows the same table overlays, so this is
the width of the narrowest of them (see
`markdown-modern-render--table-window-width'), on any frame.  Falls back to
80 when the buffer is not displayed."
  (let ((windows (get-buffer-window-list (current-buffer) nil t)))
    (if windows
        (apply #'min (mapcar #'markdown-modern-render--table-window-width windows))
      80)))

(defun markdown-modern-render--table-delimiter-cells-p (cells)
  "Return non-nil if CELLS are those of a delimiter row, like `| --- | :-: |'.
That is the same test as the one on the row's line in
`markdown-modern-render--table': only dashes, colons and spaces, and at
least one dash."
  (and cells
       (cl-every (lambda (cell) (string-match-p "\\`[-: \t]*\\'" cell)) cells)
       (cl-some (lambda (cell) (string-search "-" cell)) cells)))

(defun markdown-modern-render--table-column-widths (rows)
  "Calculate per-column character widths from ROWS, fitted to the window.
Columns start at their widest cell (natural width).  If the table does not fit
the available width, the widest columns are narrowed one character at a time
\(down to `markdown-modern-table-min-column-width', or their natural width if
that is already smaller) until it fits.  When even that is too wide, columns go
down to their widest character, which is never split.  Columns narrower than
their content are wrapped onto multiple lines by
`markdown-modern-render--table-format-row', so the table fits the window
without eliding content.  The available width is
`markdown-modern-table-max-width' when set, otherwise the window's fixed-pitch
character capacity (see `markdown-modern-render--table-display-width')."
  (let ((widths nil)
        (minimums nil)
        (num-cols 0))
    ;; First pass: natural widths (using string-width for display accuracy),
    ;; and the widest character of each column, its narrowest possible width.
    (dolist (row rows)
      (setq num-cols (max num-cols (length row)))
      (let ((col 0)
            (is-sep (markdown-modern-render--table-delimiter-cells-p row)))
        (dolist (cell row)
          (let* ((content (if is-sep "" (markdown-modern-render--table-cell-content cell)))
                 (cell-width (string-width content))
                 (char-width (apply #'max 1 (mapcar #'char-width content))))
            (if (nth col widths)
                (setf (nth col widths) (max cell-width (nth col widths))
                      (nth col minimums) (max char-width (nth col minimums)))
              (setq widths (append widths (list cell-width))
                    minimums (append minimums (list char-width)))))
          (setq col (1+ col)))))
    ;; Floor every column at 1 so empty columns are still visible.
    (setq widths (mapcar (lambda (w) (max 1 (or w 1))) widths))
    ;; Narrow the widest columns until the table fits.  Each column's narrowing
    ;; floor is the smaller of its natural width and the configured minimum, so
    ;; short columns keep their natural width and wide columns stop at the
    ;; minimum (then wrap).  If those floors are too wide for the window, the
    ;; floor is the column's widest character instead.
    (when (> num-cols 0)
      (let* ((available-total (or markdown-modern-table-max-width
                                  (setq markdown-modern-render--table-display-width
                                        (markdown-modern-render--table-display-width))))
             (border-overhead (+ 1 num-cols (* 2 num-cols)))
             (available (max num-cols (- available-total border-overhead)))
             (floors (cl-mapcar
                      (lambda (w m)
                        (max m (min w markdown-modern-table-min-column-width)))
                      widths minimums)))
        (when (> (apply #'+ floors) available)
          (setq floors minimums))
        (while (and (> (apply #'+ widths) available)
                    ;; stop when every column has hit its floor
                    (cl-some (lambda (i) (> (nth i widths) (nth i floors)))
                             (number-sequence 0 (1- num-cols))))
          ;; shrink the column that is currently furthest above its floor
          (let ((best 0) (best-slack -1))
            (dotimes (i num-cols)
              (let ((slack (- (nth i widths) (nth i floors))))
                (when (> slack best-slack)
                  (setq best i best-slack slack))))
            (setf (nth best widths) (1- (nth best widths)))))))
    widths))

(defun markdown-modern-render--glyph-start-p (string pos)
  "Return non-nil if a line may start at POS in STRING.
It may not start inside a sequence of characters that is drawn as one: a
zero-width character such as a combining accent, variation selector or
zero width joiner belongs to the character before it, the character after a
joiner is part of the same emoji, a skin tone goes with the emoji before
it, and the second letter of a flag with the first."
  (let ((char (aref string pos))
        (before (aref string (1- pos))))
    (not (or (zerop (char-width char))
             (= before #x200D)
             (<= #x1F3FB char #x1F3FF)
             (and (<= #x1F1E6 char #x1F1FF)
                  ;; Letters pair up from the first one in a row.
                  (let ((run 0) (i (1- pos)))
                    (while (and (>= i 0) (<= #x1F1E6 (aref string i) #x1F1FF))
                      (setq run (1+ run) i (1- i)))
                    (cl-oddp run)))))))

(defun markdown-modern-render--wrap-fit (string width)
  "Return the length of the longest start of STRING that fits in WIDTH columns.
It ends where a line may start (see `markdown-modern-render--glyph-start-p'),
and holds at least the first character sequence, even if that is wider."
  (let ((fit nil) (pos 1) (len (length string)))
    (while (<= pos len)
      (when (or (= pos len) (markdown-modern-render--glyph-start-p string pos))
        (if (or (null fit) (<= (string-width string 0 pos) width))
            (setq fit pos)
          (setq pos len)))
      (setq pos (1+ pos)))
    fit))

(defun markdown-modern-render--wrap-text (text width)
  "Wrap TEXT to WIDTH screen columns, returning list of lines.
A wide character, as in Chinese or Japanese, takes two columns.  A line never
breaks inside a sequence of characters drawn as one, such as an emoji with a
skin tone.  All returned lines are at most WIDTH columns, except a single such
sequence wider than WIDTH.  Forces breaks on long words when no space is
found."
  (let ((trimmed (string-trim text)))
    (if (or (zerop (length trimmed)) (<= width 0))
        (list "")
      (let ((lines nil)
            (remaining trimmed))
        ;; Keep breaking while remaining text is wider than width
        (while (> (string-width remaining) width)
          (let* ((chunk (substring remaining 0
                                   (markdown-modern-render--wrap-fit remaining width)))
                 (last-space (string-match-p " [^ ]*$" chunk)))
            (if (and last-space (> last-space 0))
                ;; Break at last space within width
                (progn
                  (push (substring remaining 0 last-space) lines)
                  (setq remaining (string-trim-left (substring remaining last-space))))
              ;; No space in chunk - force break after its last character
              (push chunk lines)
              (setq remaining (string-trim-left (substring remaining (length chunk)))))))
        ;; Add final piece (guaranteed <= width)
        (when (> (length remaining) 0)
          (push remaining lines))
        (or (nreverse lines) (list ""))))))

(defun markdown-modern-render--table-truncate-to-width (str width)
  "Truncate STR to fit in WIDTH display columns.
Uses `string-width' for accurate multi-byte character handling."
  (if (<= (string-width str) width)
      str
    ;; Binary search for the right truncation point
    (let ((lo 0) (hi (length str)))
      (while (< (1+ lo) hi)
        (let ((mid (/ (+ lo hi) 2)))
          (if (<= (string-width (substring str 0 mid)) (- width 1))
              (setq lo mid)
            (setq hi mid))))
      (concat (substring str 0 lo) "…"))))

(defun markdown-modern-render--table-wrap-cell (content width)
  "Wrap CONTENT to WIDTH, returning a list of lines honouring the line cap.
When `markdown-modern-table-max-cell-lines' is a number, content past that many
lines is dropped and the last kept line is truncated to end with `…'."
  (let ((lines (markdown-modern-render--wrap-text content width))
        (cap markdown-modern-table-max-cell-lines))
    (if (and cap (> cap 0) (> (length lines) cap))
        (let ((kept (cl-subseq lines 0 cap)))
          ;; Mark the dropped continuation with an ellipsis on the last line.
          (setf (nth (1- cap) kept)
                (markdown-modern-render--table-truncate-to-width
                 (concat (nth (1- cap) kept) "…") width))
          kept)
      lines)))

(defun markdown-modern-render--table-row-lines (cells widths)
  "Return the lines of each of CELLS, wrapped to its column in WIDTHS.
The value has a list of lines for each column."
  (let ((col 0) (acc nil))
    (dotimes (_ (length widths))
      (let* ((width (or (nth col widths) 15))
             (content (markdown-modern-render--table-cell-content
                       (or (nth col cells) ""))))
        (push (markdown-modern-render--table-wrap-cell content width) acc))
      (setq col (1+ col)))
    (nreverse acc)))

(defconst markdown-modern-render--table-thin-blank-face '(:height 0.1)
  "Face of the narrow blanks that pad table cells to the pixel.
At a tenth of the table font, a blank is about one pixel wide.")

(defun markdown-modern-render--table-measure-strings (strings face)
  "Return the pixel width of each of STRINGS, drawn in FACE.
Measure what redisplay draws, with the buffer's face remapping, so a text
scale and the fallback fonts of Chinese, Japanese and emoji count."
  (let ((remapping face-remapping-alist))
    (with-temp-buffer
      (setq-local face-remapping-alist remapping
                  display-line-numbers nil
                  line-prefix nil
                  wrap-prefix nil)
      (mapcar (lambda (string)
                (erase-buffer)
                (insert (propertize string 'face face))
                (car (buffer-text-pixel-size nil nil t)))
              strings))))

(defun markdown-modern-render--table-pixel-layout (rows row-info widths)
  "Return the pixel widths of the columns of a table on a graphical display.
ROWS, ROW-INFO and WIDTHS are as for
`markdown-modern-render--table-create-overlays'.  A glyph of Chinese,
Japanese or an emoji is often not exactly two columns of the table font
wide, so padding cells with blanks leaves the lines of the box ragged.

The value is a plist.  :columns lists the width of each column in pixels,
including the blank on either side of the text.  That is its widest line,
or WIDTHS in characters if that is more.  :cell-px is a function of a cell
line and whether it is in the header row, and returns the same width for
that line.  :gap is a function of a number of pixels and whether it is in
the header row, and returns blanks that wide (see
`markdown-modern-render--table-pixel-gap').  :row-lines holds for each row
of ROWS nil for the delimiter row, or a cons of whether it is the header and
its lines (see `markdown-modern-render--table-row-lines'), so a row need not
be wrapped again.  Only lines with text other than ASCII are measured; the
others are counted in characters."
  (let ((faces '((nil . markdown-modern-table) (t . markdown-modern-table-header)))
        ;; For each row, whether it is the header, and its wrapped lines.
        (row-lines (make-vector (length rows) nil))
        ;; For the header and the other rows, the width of each line measured.
        (measured (list (cons nil (make-hash-table :test #'equal))
                        (cons t (make-hash-table :test #'equal))))
        (char-px nil)
        (thin-px nil))
    ;; Wrap every row as it will be drawn.
    (cl-loop for cells in rows
             for info in row-info
             for i from 0
             unless (nth 2 info)
             do (aset row-lines i
                      (cons (and (nth 3 info) t)
                            (markdown-modern-render--table-row-lines cells widths))))
    ;; Measure the lines with text other than ASCII, in the face of their row.
    (pcase-dolist (`(,header . ,face) faces)
      (let ((table (cdr (assq header measured)))
            (lines nil))
        (cl-loop for entry across row-lines
                 when (and entry (eq (car entry) header))
                 do (dolist (column (cdr entry))
                      (dolist (line column)
                        (when (string-match-p "[^[:ascii:]]" line)
                          (puthash line 0 table)))))
        (maphash (lambda (line _) (push line lines)) table)
        (let ((px (markdown-modern-render--table-measure-strings
                   (cons "0" lines) face)))
          (push (cons header (car px)) char-px)
          (cl-loop for line in lines
                   for width in (cdr px)
                   do (puthash line width table)))
        (push (cons header
                    (car (markdown-modern-render--table-measure-strings
                          '(" ") `(:inherit ,face
                                   ,@markdown-modern-render--table-thin-blank-face))))
              thin-px)))
    (let* ((cell-px
            (lambda (line header)
              (let* ((header (and header t))
                     (one (cdr (assq header char-px))))
                (+ (* 2 one)
                   (or (gethash line (cdr (assq header measured)))
                       (* (string-width line) one))))))
           (widest-char (apply #'max (mapcar #'cdr char-px)))
           (columns (vconcat (mapcar (lambda (width) (* (+ width 2) widest-char))
                                     widths))))
      (cl-loop for entry across row-lines
               when entry
               do (cl-loop for column in (cdr entry)
                           for col from 0
                           do (dolist (line column)
                                (aset columns col
                                      (max (aref columns col)
                                           (funcall cell-px line (car entry)))))))
      (list :columns (append columns nil)
            :cell-px cell-px
            :row-lines row-lines
            :gap (lambda (px header)
                   (let ((header (and header t)))
                     (markdown-modern-render--table-pixel-gap
                      px (cdr (assq header char-px))
                      (cdr (assq header thin-px)))))))))

(defun markdown-modern-render--table-pixel-gap (px char-px thin-px)
  "Return blanks that are PX pixels wide, or as close as they can get.
A blank in the table font is CHAR-PX pixels wide, and a narrow one (see
`markdown-modern-render--table-thin-blank-face') THIN-PX.  A row is drawn
as a `display' string, and Emacs ignores a `display' property inside one,
so a blank with a width in pixels is not possible there."
  (if (<= px 0)
      ""
    (let* ((wide (/ px char-px))
           (thin (round (- px (* wide char-px)) (max 1 thin-px))))
      (concat (make-string wide ?\s)
              (propertize (make-string thin ?\s)
                          'face markdown-modern-render--table-thin-blank-face)))))

(defun markdown-modern-render--table-format-row (cells widths is-separator
                                                      &optional vertical pixel)
  "Format CELLS with WIDTHS.  Return a (possibly multi-line) string block.
IS-SEPARATOR non-nil formats the `├─┼─┤' separator row.  For data rows, each
cell is wrapped to its column width and the row is as tall as the cell needing
the most lines; shorter cells are padded with blanks so the box stays aligned.
VERTICAL is the string drawn between cells, `│' by default.

PIXEL, on a graphical display, pads in pixels instead.  It is the plist
that `markdown-modern-render--table-pixel-layout' returns, with :header
added, non-nil for a header row, and :lines, the row's wrapped lines if
they are known already."
  (let ((num-cols (length widths))
        (vertical (or vertical "│")))
    (if is-separator
        ;; Separator row - single line
        (concat "├" (mapconcat (lambda (w) (make-string (+ w 2) ?─)) widths "┼") "┤")
      ;; Data row - wrap each cell to its column width, then lay the wrapped
      ;; lines out side by side.
      (let* ((cell-lines (or (plist-get pixel :lines)
                             (markdown-modern-render--table-row-lines cells widths)))
             (height (apply #'max 1 (mapcar #'length cell-lines)))
             (out nil))
        (dotimes (k height)
          (let ((parts nil))
            (dotimes (col num-cols)
              (let* ((width (or (nth col widths) 15))
                     (line (or (nth k (nth col cell-lines)) ""))
                     (pad (if pixel
                              (let ((header (plist-get pixel :header)))
                                (funcall (plist-get pixel :gap)
                                         (- (nth col (plist-get pixel :columns))
                                            (funcall (plist-get pixel :cell-px)
                                                     line header))
                                         header))
                            (make-string (max 0 (- width (string-width line))) ?\s))))
                (push (concat " " line pad " ") parts)))
            (push (concat vertical (mapconcat #'identity (nreverse parts) vertical)
                          vertical)
                  out)))
        (mapconcat #'identity (nreverse out) "\n")))))

(defun markdown-modern-render--table-border-overlay (pos string after)
  "Draw a horizontal grid line STRING as a zero-length overlay at POS.
With AFTER non-nil it is an `after-string', otherwise a `before-string'.  The
overlay carries no `display' property and is created directly (not via
`markdown-modern-render--get-overlay', whose `evaporate' flag would delete an
empty overlay), so it is an independent grid line that the reveal-at-point logic
leaves intact while a neighbouring row is being edited."
  (let ((ov (make-overlay pos pos nil t nil)))
    (overlay-put ov 'markdown-modern t)
    (if after
        (overlay-put ov 'after-string string)
      (overlay-put ov 'before-string string))
    (overlay-put ov 'priority 200)
    (overlay-put ov 'markdown-modern-type 'table-grid-line)
    (push ov markdown-modern-render--overlays)
    ov))

(defun markdown-modern-render--table-pixel-lines-p ()
  "Non-nil when table grid lines are drawn as thin lines.
On a graphical display a `│' is often shorter than the line, so the vertical
lines it draws are broken; a terminal draws box characters whole."
  (display-graphic-p))

(defun markdown-modern-render--table-thin-lines ()
  "Return how the grid of a table is drawn on a graphical display, as a plist.
:vertical is the string between two cells: a `|' in a tenth of the table
font, coloured like its background, so it is a few pixels wide and as tall as
the row.  :face is its face, also used on the `|' of the row being edited.
:color is the colour of all grid lines."
  (let* ((color (or (face-foreground 'markdown-modern-table-border nil t)
                    "gray50"))
         (face `(:inherit markdown-modern-table :height 0.1
                 :foreground ,color :background ,color)))
    (list :vertical (propertize "|" 'face face) :face face :color color)))

(defun markdown-modern-render--table-thin-row-face (thin is-header above below)
  "Return the face of a table row's text drawn with THIN grid lines.
IS-HEADER selects the header face.  ABOVE non-nil draws the line above the
row as an overline, BELOW the line below it as an underline."
  (let ((color (plist-get thin :color)))
    `(,@(and above (list :overline color))
      ,@(and below (list :underline (list :color color :position t)))
      :inherit ,(if is-header 'markdown-modern-table-header
                  'markdown-modern-table))))

(defun markdown-modern-render--table-edit-overlay (start end prop value)
  "Helper: overlay START..END with PROP set to VALUE, tagged as table-edit."
  (let ((ov (markdown-modern-render--get-overlay start end)))
    (overlay-put ov prop value)
    (overlay-put ov 'priority 200)
    (overlay-put ov 'markdown-modern-type 'table-edit)
    ov))

(defun markdown-modern-render--table-row-edit (bol eol is-header)
  "Show the table row BOL..EOL as its source, to be edited.
A row's text is one buffer line, and Emacs cannot wrap one line inside
several columns, so a row longer than the window cannot keep the grid.  The
row is shown instead as a strip of its Markdown source across the whole
width, in `markdown-modern-table-edit', with no grid lines on it.  Its `|'
show in the colour of the grid.  Nothing covers the text, so point is where
the typing goes.  IS-HEADER makes the text bold."
  (let ((ov (markdown-modern-render--get-overlay
             bol (min (point-max) (1+ eol)))))
    (overlay-put ov 'face (if is-header
                              '(markdown-modern-table-header
                                markdown-modern-table-edit)
                            'markdown-modern-table-edit))
    (overlay-put ov 'priority 200)
    (overlay-put ov 'markdown-modern-type 'table-edit))
  (dolist (i (markdown-modern-render--unescaped-pipes
              (buffer-substring-no-properties bol eol)))
    (overlay-put (markdown-modern-render--table-edit-overlay
                  (+ bol i) (+ bol i 1) 'face 'markdown-modern-table-border)
                 'priority 201)))

(defun markdown-modern-render--table (elem)
  "Render table element ELEM using per-row overlays for reliable display.
Always finds the COMPLETE table by scanning beyond element boundaries."
  (let ((start (markdown-modern-node-start elem))
        (rows nil)
        (row-info nil))
    (save-excursion
      ;; Find the true start of the table (scan backwards)
      (goto-char start)
      (beginning-of-line)
      (while (and (not (bobp))
                  (save-excursion
                    (forward-line -1)
                    (looking-at "^[ \t]*|.+|[ \t]*$")))
        (forward-line -1))
      ;; Now scan forward to collect ALL rows (no end limit)
      (let ((is-header t)
            (seen-separator nil)
            (keep-going t))
        (while (and keep-going (looking-at "^[ \t]*|.+|[ \t]*$"))
          (let* ((bol (line-beginning-position))
                 (eol (line-end-position))
                 (line (buffer-substring-no-properties bol eol))
                 (cells (markdown-modern-render--table-parse-row line))
                 ;; Cells may pad their dashes with spaces: `| --- |'.
                 (is-sep (and cells (string-match-p
                                     "^[ \t]*|[-:| \t]*-[-:| \t]*$" line))))
            (when cells
              (push cells rows)
              (push (list bol eol is-sep
                          (and is-header (not is-sep) (not seen-separator)))
                    row-info)
              (when is-sep (setq seen-separator t))
              (when (and (not is-sep) seen-separator)
                (setq is-header nil))))
          (if (= (forward-line 1) 1)
              (setq keep-going nil))))
      (setq rows (nreverse rows))
      (setq row-info (nreverse row-info))
      ;; Clear overlays in the full table region (properly tracked).  Extend one
      ;; past the last row's end so the zero-length bottom-border overlay (an
      ;; `after-string' at that position) is also released on re-render.
      (when row-info
        (let ((table-start (nth 0 (car row-info)))
              (table-end (min (1+ (nth 1 (car (last row-info)))) (point-max))))
          (markdown-modern-render--clear-region table-start table-end)))
      ;; Create per-row overlays
      (when (and rows row-info)
        (let ((widths (markdown-modern-render--table-column-widths rows)))
          (when widths
            (markdown-modern-render--table-create-overlays
             rows row-info widths)))))))

(defun markdown-modern-render--table-create-overlays (rows row-info widths)
  "Create overlays rendering table ROWS (ROW-INFO, WIDTHS) as a box grid.
Each source line gets one content overlay; the horizontal grid lines (top,
bottom and the dividers between data rows) are drawn as independent overlays
carrying `before-string'/`after-string' so they survive while an individual row
is edited.  The row overlapping `markdown-modern--revealed-region' shows as
its source, to be edited (see `markdown-modern-render--table-row-edit');
every other row shows the rendered box.  Overlays keep the buffer's
`line-prefix'/`wrap-prefix', so every screen line of the box has the same
left margin; `markdown-modern-render--table-window-width' leaves room for
it.

On a graphical display the grid is drawn with thin lines instead, see
`markdown-modern-render--table-create-thin-overlays'."
  (if (markdown-modern-render--table-pixel-lines-p)
      (markdown-modern-render--table-create-thin-overlays rows row-info widths)
    (markdown-modern-render--table-create-box-overlays rows row-info widths)))

(defun markdown-modern-render--table-create-thin-overlays (rows row-info widths)
  "Create overlays rendering table ROWS (ROW-INFO, WIDTHS) with thin lines.
A vertical line is a thin `|' (see `markdown-modern-render--table-thin-lines').
A horizontal line is an overline on the first screen line of the row below
it, and the bottom line an underline on the last screen line of the last row,
so a grid line takes no screen line of its own.  The line under the header is
the overline of the first data row, and the delimiter row is invisible; it
shows as its `| --- |' source while it or the header row is being edited, so
it can be reached and changed.  The row being edited has no lines, so the
row above it draws an underline too."
  (let* ((thin (markdown-modern-render--table-thin-lines))
         (vertical (plist-get thin :vertical))
         (layout (markdown-modern-render--table-pixel-layout rows row-info widths))
         (reveal markdown-modern--revealed-region)
         (active-of (lambda (info)
                      (and reveal
                           (<= (car reveal) (nth 1 info))
                           (>= (cdr reveal) (nth 0 info)))))
         (last-row (let ((i 0) last)
                     (dolist (info row-info last)
                       (unless (nth 2 info) (setq last i))
                       (setq i (1+ i)))))
         (show-delimiter (seq-some (lambda (info)
                                     (and (or (nth 2 info) (nth 3 info))
                                          (funcall active-of info)))
                                   row-info))
         ;; The edited row has no grid lines, so the row drawn above it
         ;; draws the line between them, as the last row does.
         (above-active (let ((i 0) above found)
                         (dolist (info row-info)
                           (cond (found)
                                 ((and (not (nth 2 info)) (funcall active-of info))
                                  (setq found t))
                                 ((not (nth 2 info)) (setq above i)))
                           (setq i (1+ i)))
                         (and found above)))
         (row-idx 0))
    (dolist (info row-info)
      (let* ((bol (nth 0 info))
             (eol (nth 1 info))
             (is-sep (nth 2 info))
             (is-hdr (nth 3 info))
             (is-last (eql row-idx last-row))
             (cells (nth row-idx rows)))
        (cond
         ((and is-sep show-delimiter)
          (markdown-modern-render--table-row-edit bol eol nil))
         (is-sep
          ;; Hide the whole line with the line break before it, so no
          ;; line of its own is left.  Hiding its own line break instead
          ;; leaves an invisible line above the next row: a pixel scroll
          ;; up from that row finds nothing above it and stops there.
          (let ((ov (if (> bol (point-min))
                        (markdown-modern-render--get-overlay (1- bol) eol)
                      (markdown-modern-render--get-overlay
                       bol (min (point-max) (1+ eol))))))
            (overlay-put ov 'invisible t)
            (overlay-put ov 'priority 200)
            (overlay-put ov 'markdown-modern-type 'table)))
         ((funcall active-of info)
          (markdown-modern-render--table-row-edit bol eol is-hdr))
         (t
          (let* ((shown (copy-sequence
                         (markdown-modern-render--table-format-row
                          cells widths nil vertical
                          (append (list :header is-hdr
                                        :lines (cdr (aref (plist-get layout :row-lines)
                                                          row-idx)))
                                  layout))))
                 (len (length shown))
                 (first-end (or (string-search "\n" shown) len))
                 (last-start (let ((i (seq-position (reverse shown) ?\n)))
                               (if i (- len i) 0)))
                 (ov (markdown-modern-render--get-overlay bol eol)))
            ;; Append, so a vertical line keeps its own face.
            (add-face-text-property
             0 len (markdown-modern-render--table-thin-row-face
                    thin is-hdr nil nil)
             t shown)
            (add-face-text-property 0 first-end
                                    (list :overline (plist-get thin :color))
                                    nil shown)
            (when (or is-last (eql row-idx above-active))
              (add-face-text-property
               last-start len
               (list :underline (list :color (plist-get thin :color)
                                      :position t))
               nil shown))
            (overlay-put ov 'display shown)
            (overlay-put ov 'priority 200)
            (overlay-put ov 'markdown-modern-type 'table))))
        (setq row-idx (1+ row-idx))))))

(defun markdown-modern-render--table-create-box-overlays (rows row-info widths)
  "Create overlays rendering table ROWS (ROW-INFO, WIDTHS) in box characters.
See `markdown-modern-render--table-create-overlays'."
  (let* ((top-border (propertize
                      (concat "┌" (mapconcat (lambda (w) (make-string (+ w 2) ?─)) widths "┬") "┐\n")
                      'face 'markdown-modern-table))
         (bottom-border (propertize
                         (concat "\n└" (mapconcat (lambda (w) (make-string (+ w 2) ?─)) widths "┴") "┘")
                         'face 'markdown-modern-table))
         (row-separator (propertize
                         (concat "├" (mapconcat (lambda (w) (make-string (+ w 2) ?─)) widths "┼") "┤\n")
                         'face 'markdown-modern-table))
         (num-rows (length row-info))
         (reveal markdown-modern--revealed-region)
         (row-idx 0))
    (dolist (info row-info)
      (let* ((bol (nth 0 info))
             (eol (nth 1 info))
             (is-sep (nth 2 info))
             (is-hdr (nth 3 info))
             (is-first (= row-idx 0))
             (is-last (= row-idx (1- num-rows)))
             (prev-is-sep (and (> row-idx 0)
                               (nth 2 (nth (1- row-idx) row-info))))
             (cells (nth row-idx rows))
             ;; A row is "active" when the reveal region (a single table line)
             ;; overlaps it; at most one row matches.
             (active (and reveal
                          (<= (car reveal) eol)
                          (>= (cdr reveal) bol))))
        ;; Top grid line above the first row.
        (when is-first
          (markdown-modern-render--table-border-overlay bol top-border nil))
        ;; Divider above this row, between two consecutive data rows.
        (when (and (not is-first) (not is-sep) (not prev-is-sep))
          (markdown-modern-render--table-border-overlay bol row-separator nil))
        ;; The row itself: editable when active, boxed otherwise.
        (cond
         (active
          ;; The delimiter row too, so its alignment markers can be edited.
          (markdown-modern-render--table-row-edit bol eol is-hdr))
         (t
          (let ((formatted (markdown-modern-render--table-format-row cells widths is-sep))
                (face (if is-hdr 'markdown-modern-table-header 'markdown-modern-table))
                (ov (markdown-modern-render--get-overlay bol eol)))
            ;; Do NOT override line-prefix/wrap-prefix here.  The buffer's
            ;; left-margin `wrap-prefix' reaches the embedded continuation lines
            ;; of a multi-line cell no matter what the overlay says, so the table
            ;; instead inherits the margin uniformly (first and continuation
            ;; lines alike) and stays internally aligned; the fit budget in
            ;; `markdown-modern-render--table-window-width' reserves room for it.
            (overlay-put ov 'display (propertize formatted 'face face))
            (overlay-put ov 'priority 200)
            (overlay-put ov 'markdown-modern-type 'table))))
        ;; Bottom grid line below the last row.
        (when is-last
          (markdown-modern-render--table-border-overlay eol bottom-border t)))
      (setq row-idx (1+ row-idx)))))

(defun markdown-modern-render--table-row (row)
  "Render a single table ROW."
  (let ((start (plist-get row :start))
        (end (plist-get row :end))
        (is-header (plist-get row :is-header)))
    (save-excursion
      (goto-char start)
      ;; Transform | characters to box-drawing characters
      (while (re-search-forward "|" (1+ end) t)
        (let ((ov (markdown-modern-render--get-overlay (1- (point)) (point))))
          (overlay-put ov 'display
                       (propertize (string (cdr (assq 'vertical markdown-modern-render--table-chars)))
                                  'face 'markdown-modern-table-border))
          (overlay-put ov 'markdown-modern-type 'table-border)))
      ;; Apply header face if needed
      (when is-header
        (let ((ov (markdown-modern-render--get-overlay start end)))
          (overlay-put ov 'face 'markdown-modern-table-header)
          (overlay-put ov 'markdown-modern-type 'table-header)
          (overlay-put ov 'priority -5))))))

;;; Extended Element Rendering

(defun markdown-modern-render--footnote-ref (elem)
  "Render footnote reference element ELEM."
  (let ((start (markdown-modern-node-start elem))
        (end (markdown-modern-node-end elem)))
    (save-excursion
      (goto-char start)
      (when (looking-at "\\[\\^\\([^]]+\\)\\]")
        (let ((ref (match-string 1)))
          ;; Display as superscript
          (let ((ov (markdown-modern-render--get-overlay start end)))
            (overlay-put ov 'display
                         (propertize ref 'face 'markdown-modern-footnote-ref
                                    'display '(raise 0.3)))
            (overlay-put ov 'help-echo (format "Footnote: %s" ref))
            (overlay-put ov 'markdown-modern-type 'footnote-ref)))))))

;;; LaTeX-to-Unicode Conversion Tables

(defconst markdown-modern-render--latex-symbols
  '(;; Greek lowercase
    ("\\alpha" . "α") ("\\beta" . "β") ("\\gamma" . "γ") ("\\delta" . "δ")
    ("\\epsilon" . "ε") ("\\varepsilon" . "ε") ("\\zeta" . "ζ") ("\\eta" . "η")
    ("\\theta" . "θ") ("\\vartheta" . "ϑ") ("\\iota" . "ι") ("\\kappa" . "κ")
    ("\\lambda" . "λ") ("\\mu" . "μ") ("\\nu" . "ν") ("\\xi" . "ξ")
    ("\\pi" . "π") ("\\varpi" . "ϖ") ("\\rho" . "ρ") ("\\varrho" . "ϱ")
    ("\\sigma" . "σ") ("\\varsigma" . "ς") ("\\tau" . "τ") ("\\upsilon" . "υ")
    ("\\phi" . "φ") ("\\varphi" . "φ") ("\\chi" . "χ") ("\\psi" . "ψ")
    ("\\omega" . "ω")
    ;; Greek uppercase
    ("\\Gamma" . "Γ") ("\\Delta" . "Δ") ("\\Theta" . "Θ") ("\\Lambda" . "Λ")
    ("\\Xi" . "Ξ") ("\\Pi" . "Π") ("\\Sigma" . "Σ") ("\\Upsilon" . "Υ")
    ("\\Phi" . "Φ") ("\\Psi" . "Ψ") ("\\Omega" . "Ω")
    ;; Operators
    ("\\int" . "∫") ("\\iint" . "∬") ("\\iiint" . "∭")
    ("\\oint" . "∮") ("\\sum" . "∑") ("\\prod" . "∏")
    ("\\partial" . "∂") ("\\nabla" . "∇") ("\\infty" . "∞")
    ("\\cdot" . "·") ("\\times" . "×") ("\\pm" . "±") ("\\mp" . "∓")
    ("\\div" . "÷") ("\\star" . "⋆") ("\\circ" . "∘") ("\\bullet" . "∙")
    ("\\oplus" . "⊕") ("\\otimes" . "⊗")
    ;; Relations
    ("\\leq" . "≤") ("\\le" . "≤") ("\\geq" . "≥") ("\\ge" . "≥")
    ("\\neq" . "≠") ("\\ne" . "≠") ("\\approx" . "≈") ("\\equiv" . "≡")
    ("\\sim" . "∼") ("\\simeq" . "≃") ("\\cong" . "≅") ("\\propto" . "∝")
    ("\\ll" . "≪") ("\\gg" . "≫") ("\\prec" . "≺") ("\\succ" . "≻")
    ;; Set theory
    ("\\in" . "∈") ("\\notin" . "∉") ("\\ni" . "∋")
    ("\\subset" . "⊂") ("\\supset" . "⊃")
    ("\\subseteq" . "⊆") ("\\supseteq" . "⊇")
    ("\\cup" . "∪") ("\\cap" . "∩")
    ("\\emptyset" . "∅") ("\\varnothing" . "∅")
    ;; Arrows
    ("\\to" . "→") ("\\rightarrow" . "→") ("\\leftarrow" . "←")
    ("\\leftrightarrow" . "↔")
    ("\\Rightarrow" . "⇒") ("\\Leftarrow" . "⇐")
    ("\\Leftrightarrow" . "⇔") ("\\iff" . "⇔")
    ("\\mapsto" . "↦") ("\\uparrow" . "↑") ("\\downarrow" . "↓")
    ;; Logic
    ("\\forall" . "∀") ("\\exists" . "∃") ("\\nexists" . "∄")
    ("\\neg" . "¬") ("\\lnot" . "¬")
    ("\\wedge" . "∧") ("\\land" . "∧")
    ("\\vee" . "∨") ("\\lor" . "∨")
    ("\\top" . "⊤") ("\\bot" . "⊥") ("\\vdash" . "⊢") ("\\models" . "⊨")
    ;; Dots
    ("\\ldots" . "…") ("\\cdots" . "⋯") ("\\vdots" . "⋮") ("\\ddots" . "⋱")
    ("\\dots" . "…")
    ;; Misc symbols
    ("\\hbar" . "ℏ") ("\\ell" . "ℓ") ("\\Re" . "ℜ") ("\\Im" . "ℑ")
    ("\\aleph" . "ℵ") ("\\wp" . "℘")
    ("\\angle" . "∠") ("\\triangle" . "△")
    ("\\diamond" . "⋄") ("\\langle" . "⟨") ("\\rangle" . "⟩")
    ;; Spacing commands (replace with appropriate space or nothing)
    ("\\quad" . " ") ("\\qquad" . "  ") ("\\," . " ") ("\\;" . " ")
    ("\\!" . "") ("\\:" . " ") ("\\ " . " "))
  "Alist mapping LaTeX commands to Unicode characters.")

(defconst markdown-modern-render--latex-superscripts
  '((?0 . ?⁰) (?1 . ?¹) (?2 . ?²) (?3 . ?³) (?4 . ?⁴)
    (?5 . ?⁵) (?6 . ?⁶) (?7 . ?⁷) (?8 . ?⁸) (?9 . ?⁹)
    (?+ . ?⁺) (?- . ?⁻) (?= . ?⁼) (?\( . ?⁽) (?\) . ?⁾)
    (?n . ?ⁿ) (?i . ?ⁱ) (?x . ?ˣ) (?y . ?ʸ)
    (?a . ?ᵃ) (?b . ?ᵇ) (?c . ?ᶜ) (?d . ?ᵈ) (?e . ?ᵉ)
    (?f . ?ᶠ) (?g . ?ᵍ) (?h . ?ʰ) (?j . ?ʲ) (?k . ?ᵏ)
    (?l . ?ˡ) (?m . ?ᵐ) (?o . ?ᵒ) (?p . ?ᵖ) (?r . ?ʳ)
    (?s . ?ˢ) (?t . ?ᵗ) (?u . ?ᵘ) (?v . ?ᵛ) (?w . ?ʷ) (?z . ?ᶻ)
    (?A . ?ᴬ) (?B . ?ᴮ) (?D . ?ᴰ) (?E . ?ᴱ) (?G . ?ᴳ)
    (?H . ?ᴴ) (?I . ?ᴵ) (?J . ?ᴶ) (?K . ?ᴷ) (?L . ?ᴸ)
    (?M . ?ᴹ) (?N . ?ᴺ) (?O . ?ᴼ) (?P . ?ᴾ) (?R . ?ᴿ)
    (?T . ?ᵀ) (?U . ?ᵁ) (?V . ?ⱽ) (?W . ?ᵂ))
  "Alist mapping characters to their Unicode superscript equivalents.")

(defconst markdown-modern-render--latex-subscripts
  '((?0 . ?₀) (?1 . ?₁) (?2 . ?₂) (?3 . ?₃) (?4 . ?₄)
    (?5 . ?₅) (?6 . ?₆) (?7 . ?₇) (?8 . ?₈) (?9 . ?₉)
    (?+ . ?₊) (?- . ?₋) (?= . ?₌) (?\( . ?₍) (?\) . ?₎)
    (?a . ?ₐ) (?e . ?ₑ) (?h . ?ₕ) (?i . ?ᵢ) (?j . ?ⱼ)
    (?k . ?ₖ) (?l . ?ₗ) (?m . ?ₘ) (?n . ?ₙ) (?o . ?ₒ)
    (?p . ?ₚ) (?r . ?ᵣ) (?s . ?ₛ) (?t . ?ₜ) (?u . ?ᵤ)
    (?v . ?ᵥ) (?x . ?ₓ))
  "Alist mapping characters to their Unicode subscript equivalents.")

(defun markdown-modern-render--latex-convert-scripts (str map prefix)
  "Convert characters in STR using MAP (super/subscript alist).
PREFIX is the script marker (\"^\" or \"_\") used for unconvertible chars."
  (let ((result "")
        (i 0)
        (len (length str)))
    (while (< i len)
      (let* ((ch (aref str i))
             (mapped (cdr (assq ch map))))
        (cond
         (mapped
          (setq result (concat result (string mapped))))
         ;; A nested script marker, as in e^{-x^2}: the text is raised
         ;; or lowered already.
         ((memq ch '(?^ ?_)))
         ;; No mapping: keep prefix + char for visibility
         (t (setq result (concat result prefix (string ch))))))
      (setq i (1+ i)))
    result))

(defun markdown-modern-render--latex-to-unicode (latex-str)
  "Convert LATEX-STR to Unicode representation.
Handles symbols, superscripts, subscripts, sqrt, frac, and text commands."
  (let ((s latex-str)
        (case-fold-search nil))
    ;; 1. Replace \sqrt{...} → √(...) and \sqrt x → √x
    (let ((pos 0))
      (while (string-match "\\\\sqrt{\\([^}]*\\)}" s pos)
        (let ((repl (concat "√(" (match-string 1 s) ")")))
          (setq s (replace-match repl t t s))
          (setq pos (+ (match-beginning 0) (length repl))))))
    (let ((pos 0))
      (while (string-match "\\\\sqrt \\([a-zA-Z0-9]\\)" s pos)
        (let ((repl (concat "√" (match-string 1 s))))
          (setq s (replace-match repl t t s))
          (setq pos (+ (match-beginning 0) (length repl))))))

    ;; 2. Replace \frac{a}{b} → a⁄b
    (let ((pos 0))
      (while (string-match "\\\\frac{\\([^}]*\\)}{\\([^}]*\\)}" s pos)
        (let ((repl (concat (match-string 1 s) "⁄" (match-string 2 s))))
          (setq s (replace-match repl t t s))
          (setq pos (+ (match-beginning 0) (length repl))))))

    ;; 3. Replace \text{...}, \mathrm{...}, \operatorname{...} → just the text
    (let ((pos 0))
      (while (string-match "\\\\\\(?:text\\|mathrm\\|operatorname\\|mathit\\|mathbf\\|textbf\\){\\([^}]*\\)}" s pos)
        (let ((repl (match-string 1 s)))
          (setq s (replace-match repl t t s))
          (setq pos (+ (match-beginning 0) (length repl))))))

    ;; 4. Replace \left and \right (sizing commands) - remove them
    (setq s (replace-regexp-in-string "\\\\left\\b" "" s))
    (setq s (replace-regexp-in-string "\\\\right\\b" "" s))

    ;; 5. Replace all known \command symbols (longest match first)
    (let ((sorted-symbols (sort (copy-sequence markdown-modern-render--latex-symbols)
                                (lambda (a b) (> (length (car a)) (length (car b)))))))
      (dolist (pair sorted-symbols)
        (let ((cmd (car pair))
              (uni (cdr pair)))
          ;; Match command followed by non-letter (word boundary) or end of string
          (let ((re (concat (regexp-quote cmd) "\\(?:[^a-zA-Z]\\|$\\)"))
                (pos 0))
            (while (string-match re s pos)
              (let ((end-pos (+ (match-beginning 0) (length cmd))))
                (setq s (concat (substring s 0 (match-beginning 0))
                                uni
                                (substring s end-pos)))
                (setq pos (+ (match-beginning 0) (length uni)))))))))

    ;; 6. Convert ^{...} and ^x to superscripts
    (let ((pos 0))
      (while (and (< pos (length s))
                  (string-match "\\^{\\([^}]*\\)}" s pos))
        (let* ((content (match-string 1 s))
               (repl (markdown-modern-render--latex-convert-scripts
                      content markdown-modern-render--latex-superscripts "")))
          (setq s (replace-match repl t t s))
          (setq pos (+ (match-beginning 0) (length repl))))))
    ;; Single char superscript: ^x (but not ^{ which was handled above)
    (let ((pos 0))
      (while (and (< pos (length s))
                  (string-match "\\^\\([^{ \t\n]\\)" s pos))
        (let* ((ch-str (match-string 1 s))
               (ch (aref ch-str 0))
               (mapped (cdr (assq ch markdown-modern-render--latex-superscripts))))
          (if mapped
              (progn
                (setq s (replace-match (string mapped) t t s))
                (setq pos (+ (match-beginning 0) 1)))
            ;; No mapping available - skip past this ^ and char
            (setq pos (match-end 0))))))

    ;; 7. Convert _{...} and _x to subscripts
    (let ((pos 0))
      (while (and (< pos (length s))
                  (string-match "_{\\([^}]*\\)}" s pos))
        (let* ((content (match-string 1 s))
               (repl (markdown-modern-render--latex-convert-scripts
                      content markdown-modern-render--latex-subscripts "")))
          (setq s (replace-match repl t t s))
          (setq pos (+ (match-beginning 0) (length repl))))))
    ;; Single char subscript: _x
    (let ((pos 0))
      (while (and (< pos (length s))
                  (string-match "_\\([^{ \t\n]\\)" s pos))
        (let* ((ch-str (match-string 1 s))
               (ch (aref ch-str 0))
               (mapped (cdr (assq ch markdown-modern-render--latex-subscripts))))
          (if mapped
              (progn
                (setq s (replace-match (string mapped) t t s))
                (setq pos (+ (match-beginning 0) 1)))
            ;; No mapping available - skip past
            (setq pos (match-end 0))))))

    ;; 8. Strip remaining bare { and }
    (setq s (replace-regexp-in-string "[{}]" "" s))

    ;; 9. Clean up extra whitespace
    (setq s (replace-regexp-in-string "  +" " " s))
    (setq s (string-trim s))

    s))

(defun markdown-modern-render--math (elem)
  "Render inline math element ELEM.
Converts LaTeX to Unicode, hides $ delimiters, replaces content."
  (let* ((start (markdown-modern-node-start elem))
         (end (markdown-modern-node-end elem))
         (content-start (1+ start))
         (content-end (1- end)))
    (when (< content-start content-end)
      (let* ((latex (buffer-substring-no-properties content-start content-end))
             (unicode (markdown-modern-render--latex-to-unicode latex))
             (display-str (propertize unicode 'face 'markdown-modern-math)))
        ;; Hide opening $
        (let ((ov (markdown-modern-render--get-overlay start content-start)))
          (overlay-put ov 'display "")
          (overlay-put ov 'markdown-modern-type 'math-delim))
        ;; Replace content with Unicode conversion
        (let ((ov (markdown-modern-render--get-overlay content-start content-end)))
          (overlay-put ov 'display display-str)
          (overlay-put ov 'markdown-modern-type 'math-content)
          (overlay-put ov 'priority 110)
          (overlay-put ov 'help-echo (format "LaTeX: $%s$" latex)))
        ;; Hide closing $
        (let ((ov (markdown-modern-render--get-overlay content-end end)))
          (overlay-put ov 'display "")
          (overlay-put ov 'markdown-modern-type 'math-delim))))))

(defun markdown-modern-render--math-block (elem)
  "Render display math block element ELEM.
Converts LaTeX to Unicode using 3-overlay approach:
hide opening $$ line, display converted content, hide closing $$ line."
  (let* ((start (markdown-modern-node-start elem))
         (end (markdown-modern-node-end elem)))
    (save-excursion
      (goto-char start)
      ;; Find opening $$ line end
      (when (looking-at "^\\$\\$[ \t]*\r?$")
        (let* ((open-line-end (min (1+ (line-end-position)) end))
               (content-start open-line-end)
               (close-start (save-excursion
                              (goto-char end)
                              (if (re-search-backward "^\\$\\$[ \t]*\r?$"
                                                      content-start t)
                                  (match-beginning 0)
                                end))))
          (when (< content-start close-start)
            (let* ((latex (string-trim
                           (buffer-substring-no-properties
                            content-start close-start)))
                   (unicode (markdown-modern-render--latex-to-unicode latex))
                   (display-str (propertize unicode 'face 'markdown-modern-math)))
              ;; Hide opening $$ line
              (let ((ov (markdown-modern-render--get-overlay start open-line-end)))
                (overlay-put ov 'display "")
                (overlay-put ov 'markdown-modern-type 'math-block-delim))
              ;; Replace content with Unicode conversion
              (let ((ov (markdown-modern-render--get-overlay content-start close-start)))
                (overlay-put ov 'display display-str)
                (overlay-put ov 'markdown-modern-type 'math-block-content)
                (overlay-put ov 'priority 110)
                (overlay-put ov 'help-echo (format "LaTeX: $$%s$$" latex))
                ;; Apply scale via face height on the overlay itself
                (when (and markdown-modern-math-block-scale
                           (/= markdown-modern-math-block-scale 1.0))
                  (overlay-put ov 'face
                               (list :height markdown-modern-math-block-scale))))
              ;; Hide closing $$ line
              (let ((ov (markdown-modern-render--get-overlay close-start end)))
                (overlay-put ov 'display "")
                (overlay-put ov 'markdown-modern-type 'math-block-delim)))))))))

(defcustom markdown-modern-cache-directory
  (expand-file-name "markdown-modern" (or (getenv "XDG_CACHE_HOME") "~/.cache"))
  "Directory for caching rendered diagrams."
  :type 'directory
  :group 'markdown-modern-media)

;;; Mermaid Diagram Rendering (SVG)

(defvar markdown-modern-render--diagram-map
  (let ((map (make-sparse-keymap)))
    ;; Keep reveal-at-point from replacing the image before mouse-up.
    (define-key map [down-mouse-1] #'ignore)
    (define-key map [mouse-1] #'markdown-modern-focus-diagram)
    (define-key map [mouse-2] #'markdown-modern-focus-diagram)
    map)
  "Mouse bindings for focused diagram viewing.")

(defvar-local markdown-modern-render--mermaid-cache nil
  "Hash table caching mermaid diagram SVG by content hash.")

(defun markdown-modern-render--mermaid-cache ()
  "Return the mermaid SVG cache, creating if needed."
  (unless markdown-modern-render--mermaid-cache
    (setq markdown-modern-render--mermaid-cache (make-hash-table :test 'equal)))
  markdown-modern-render--mermaid-cache)

(defun markdown-modern-render--mermaid-bounds (start end)
  "Return opening-fence end, content start and closing-fence start.
Read a Mermaid fence between START and END, accepting backticks or tildes."
  (save-excursion
    (goto-char start)
    (let ((case-fold-search t))
      (when (looking-at "[ \t]*\\(`\\{3,\\}\\|~\\{3,\\}\\)[ \t]*mermaid[ \t]*\r?$")
        (let* ((fence (match-string-no-properties 1))
               (fence-end (line-end-position))
               (content-start (min end (1+ fence-end)))
               (closing (format "^[ \t]*%c\\{%d,\\}[ \t]*\r?$"
                                (aref fence 0) (length fence))))
          (goto-char end)
          (list fence-end content-start
                (if (re-search-backward closing content-start t)
                    (match-beginning 0) end)))))))

(defun markdown-modern-render--mermaid (elem)
  "Render Mermaid diagram element ELEM as inline SVG."
  (let ((start (markdown-modern-node-start elem))
        (end (markdown-modern-node-end elem)))
    (save-excursion
      (goto-char start)
      (when-let* ((bounds (markdown-modern-render--mermaid-bounds start end)))
        (let* ((content-start (nth 1 bounds))
               (content-end (nth 2 bounds))
               (diagram-code (buffer-substring-no-properties content-start content-end))
               (cache-key (md5 (concat diagram-code
                                      (prin1-to-string (markdown-modern-mermaid--theme-colors)))))
               (cache (markdown-modern-render--mermaid-cache))
               (cached (gethash cache-key cache 'missing))
               ;; Cache failures too: a diagram that cannot be drawn is then
               ;; parsed and reported once, not on every render.
               (svg-string (if (not (eq cached 'missing))
                               cached
                             (puthash cache-key
                                      (condition-case err
                                          (markdown-modern-mermaid-render diagram-code)
                                        (error
                                         (message "markdown-modern: mermaid render error: %s" (error-message-string err))
                                         nil))
                                      cache))))
          (if svg-string
              (condition-case img-err
                  (markdown-modern-render--display-mermaid-svg start end svg-string cache-key)
                (error
                 (message "markdown-modern: mermaid SVG display error: %s" (error-message-string img-err))
                 (markdown-modern-render--mermaid-source-fallback elem)))
            ;; Unsupported diagram type or error - show as styled code block
            (markdown-modern-render--mermaid-source-fallback elem)))))))

(defun markdown-modern-render--display-mermaid-svg (start end svg-string &optional cache-key)
  "Display SVG-STRING as an inline image in region START to END.
The image is built from the SVG data in memory (no temp file) and cached by
CACHE-KEY (or the SVG hash).  Because jit-lock re-renders a block every time it
scrolls back into view, caching the image object means the SVG is converted to
an image only once per unique diagram, not on every render."
  (when (and svg-string
             (> (length svg-string) 0)
             (<= start (point-max))
             (<= end (point-max)))
    (let* ((key (cons 'img (or cache-key (md5 svg-string))))
           (cache (markdown-modern-render--mermaid-cache))
           (image (or (gethash key cache)
                      (let ((img (create-image svg-string 'svg t
                                               :scale 2.0
                                               :max-width (* 2 (or markdown-modern-image-max-width 600)))))
                        (puthash key img cache)
                        img))))
      (when image
        (markdown-modern-render--clear-region start end)
        (let ((ov (markdown-modern-render--get-overlay start end)))
          (overlay-put ov 'display image)
          (overlay-put ov 'help-echo
                       "Click to focus diagram (zoom and pan); C-c C-v d from source")
          (overlay-put ov 'keymap markdown-modern-render--diagram-map)
          (overlay-put ov 'mouse-face 'highlight)
          (overlay-put ov 'markdown-modern-type 'mermaid-svg)
          (overlay-put ov 'priority 200))))))

(defun markdown-modern-render--mermaid-source-fallback (elem)
  "Render Mermaid ELEM as styled code block for unsupported diagram types."
  (let ((start (markdown-modern-node-start elem))
        (end (markdown-modern-node-end elem)))
    (save-excursion
      (goto-char start)
      (when-let* ((bounds (markdown-modern-render--mermaid-bounds start end)))
        (let* ((fence-end (nth 0 bounds))
               (closing-fence (nth 2 bounds))
               (content-start (nth 1 bounds)))
          ;; Replace opening fence with mermaid label
          (let ((ov (markdown-modern-render--get-overlay start fence-end)))
            (overlay-put ov 'display
                         (propertize " mermaid "
                                    'face 'markdown-modern-code-block-language))
            (overlay-put ov 'markdown-modern-type 'mermaid-fallback)
            (overlay-put ov 'priority 100))
          ;; Apply background to content lines
          (when (< content-start closing-fence)
            (save-excursion
              (goto-char content-start)
              (while (< (point) closing-fence)
                (let* ((bol (line-beginning-position))
                       (eol (line-end-position))
                       (line-end (min (1+ eol) closing-fence)))
                  (let ((ov (markdown-modern-render--get-overlay bol line-end)))
                    (overlay-put ov 'face 'markdown-modern-code-block)
                    (overlay-put ov 'markdown-modern-type 'mermaid-fallback)
                    (overlay-put ov 'priority 10)))
                (forward-line 1))))
          ;; Hide closing fence
          (when (< closing-fence end)
            (let ((ov (markdown-modern-render--get-overlay closing-fence end)))
              (overlay-put ov 'display "")
              (overlay-put ov 'markdown-modern-type 'mermaid-fallback)
              (overlay-put ov 'priority 100))))))))

(defcustom markdown-modern-math-block-scale 1.4
  "Scale factor for display math block text relative to normal font size.
A value of 1.4 means display math is shown at 140% of normal size.
Set to 1.0 for same size as body text."
  :type 'number
  :group 'markdown-modern-math)

;;; Enhanced Math Rendering with SVG

(defcustom markdown-modern-math-renderer 'text
  "Method for rendering LaTeX math.
`text' - Styled text display (default, no dependencies)
`svg'  - SVG rendering via tex2svg or similar
`preview' - Use preview-latex if available"
  :type '(choice (const :tag "Styled text" text)
                 (const :tag "SVG rendering" svg)
                 (const :tag "preview-latex" preview))
  :group 'markdown-modern-math)

(defcustom markdown-modern-tex2svg-executable "tex2svg"
  "Path to tex2svg executable (from MathJax-node)."
  :type 'string
  :group 'markdown-modern-math)

(defun markdown-modern-tex2svg-available-p ()
  "Check if tex2svg is available."
  (executable-find markdown-modern-tex2svg-executable))

(defun markdown-modern-render--math-enhanced (elem)
  "Render math ELEM with the configured renderer."
  (pcase markdown-modern-math-renderer
    ('svg (if (markdown-modern-tex2svg-available-p)
              (markdown-modern-render--math-svg elem)
            (markdown-modern-render--math elem)))
    ('preview (markdown-modern-render--math-preview elem))
    (_ (markdown-modern-render--math elem))))

(defun markdown-modern-render--math-svg (elem)
  "Render math ELEM to SVG."
  (let ((start (markdown-modern-node-start elem))
        (end (markdown-modern-node-end elem)))
    (save-excursion
      (goto-char start)
      (when (looking-at "\\$\\([^$]+\\)\\$")
        (let* ((latex (match-string 1))
               (hash (md5 latex))
               (cache-path (expand-file-name
                           (format "math-%s.svg" hash)
                           markdown-modern-cache-directory)))
          (if (file-exists-p cache-path)
              ;; Use cached SVG
              (let ((image (create-image cache-path 'svg nil :ascent 'center)))
                (let ((ov (markdown-modern-render--get-overlay start end)))
                  (overlay-put ov 'display image)
                  (overlay-put ov 'help-echo (format "LaTeX: %s" latex))
                  (overlay-put ov 'markdown-modern-type 'math-svg)))
            ;; Render and cache
            (markdown-modern-render--math elem)))))))  ; Fallback to text for now

(defun markdown-modern-render--math-preview (elem)
  "Render math ELEM using preview-latex if available."
  (if (featurep 'preview)
      ;; preview-latex available
      (let ((_start (markdown-modern-node-start elem))
            (_end (markdown-modern-node-end elem)))
        ;; Use preview-latex machinery
        (markdown-modern-render--math elem))  ; Simplified - full integration would be complex
    ;; Fallback
    (markdown-modern-render--math elem)))

(provide 'markdown-modern-render)
;;; markdown-modern-render.el ends here
