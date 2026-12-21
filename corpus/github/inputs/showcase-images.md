## 9. Images

A local image: ![Gradient](showcase/gradient.png)

A local image with a title: ![Blue box](showcase/blue.png "A title")

A data image: ![Data image](data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAADAAAAAYCAIAAAAzn+mLAAAAMElEQVR4nO3OQQ0AMAgEMJSgGcebC45Hkwpo9bxTKj4QEhISSg+EhISE0gMhIaFlH3fYiurU3cTAAAAAAElFTkSuQmCC)

A missing local image: ![Missing image alt text](showcase/does-not-exist.png)

A remote image: ![Remote image](https://upload.wikimedia.org/wikipedia/commons/4/47/PNG_transparency_demonstration_1.png)

An HTML image with a width: <img src="showcase/gradient.png" width="120" alt="Sized">

An HTML image at half width: <img src="showcase/gradient.png" width="50%" alt="Half width">

<p align="center"><img src="showcase/blue.png" alt="Centred image"></p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="showcase/blue.png">
  <img alt="Picture element" src="showcase/gradient.png">
</picture>

A local SVG image: ![Vector shape](showcase/shape.svg)

<img src="showcase/blue.png" align="left" alt="Floated left"> Text beside a left-aligned image wraps around it, as a browser draws it. At a narrow width the lines beside the image are shorter, and once the text passes the image's lower edge it runs the full width of the column again.

<img src="showcase/gradient.png" align="right" alt="Floated right on its own line">

A right-aligned image written on its own line floats into the paragraph after it, which wraps around it on the left ([floating images](API_MANUAL.md#floating-images)).

Local, SVG and remote images draw as the image settings allow, and an image is not a link ([differences](API_MANUAL.md#differences-from-github)).
