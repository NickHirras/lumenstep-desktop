# Tidewatch

A small LumenKit app that plots a day of tide levels from four harmonic
constituents. The stations and constants are invented for this sample.
Do not use it for navigation.

- `TideModel` computes levels and finds high and low water.
- `ChartView` draws the curve with LumenKit. Click or drag to read a time.
- `AppController` builds the window and prints each day's turns to the
  ProjectCenter output panel.
