---
# .File.ContentBaseName = name of the post folder (page bundle),
# quindi "my-post" becomes "My Post".
title: "{{ replace .File.ContentBaseName "-" " " | title }}"
date: {{ .Date }}
# draft: true -> only visible locally (hugo server -D), excluded from the build.
draft: true
# Used in previews, meta tags and the RSS feed.
description: ""
tags: []
categories: []

## Optional parameters (uncomment to use them) ##

# Star next to the title in the post list
# isStarred: true

# Exclude this post from the RSS feed
# exclude_from_rss: true

# Table of contents: overrides params.toc in hugo.toml
# toc: false

# Math formulas with KaTeX
# math: true

# Social/Open Graph image (path relative to the post folder)
# images: ["copertina.jpg"]

# Hide the previous/next navigation on this post only
# postNav: false

# Last modified date
# lastmod: {{ .Date }}
---

Write the post here.
