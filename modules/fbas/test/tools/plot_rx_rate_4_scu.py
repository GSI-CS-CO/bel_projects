
import numpy as np
import matplotlib.pyplot as plt
import csv

# Read measurement data
filename = "measurement_rx_rate_4_scu.csv"

with open(filename, "r", newline="") as file:
    reader = csv.reader(file, delimiter=",")
    data = [
        [value.strip() for value in row if value.strip()]
        for row in reader
        if any(value.strip() for value in row)
    ]

# Extract data
tx_rate = np.array([float(x) for x in data[0][1:]])

# DM BC = 0 KHz
rx_min_0 = np.array([float(x) for x in data[1][1:]])
rx_max_0 = np.array([float(x) for x in data[2][1:]])
eca_min_0 = np.array([float(x) for x in data[3][1:]])
eca_max_0 = np.array([float(x) for x in data[4][1:]])

# DM BC = 3,3 KHz
rx_min_3 = np.array([float(x) for x in data[5][1:]])
rx_max_3 = np.array([float(x) for x in data[6][1:]])
eca_min_3 = np.array([float(x) for x in data[7][1:]])
eca_max_3 = np.array([float(x) for x in data[8][1:]])


# Calculate mean values and asymmetric error bars
def calculate_errors(min_values, max_values):

    minimum = np.minimum(min_values, max_values)
    maximum = np.maximum(min_values, max_values)

    mean = (minimum + maximum) / 2

    lower_error = mean - minimum
    upper_error = maximum - mean

    return mean, [lower_error, upper_error]


# Function to show minimum and maximum values on the graph

def add_min_max_labels(ax, x, min_values, max_values,
                       color, x_offset=0, offset=8, fontsize=8):

    minimum = np.minimum(min_values, max_values)
    maximum = np.maximum(min_values, max_values)

    for i in range(len(x)):

        # Minimum value
        ax.annotate(
            f'{minimum[i]:.0f}',
            (x[i], minimum[i]),
            textcoords='offset points',
            xytext=(x_offset, -offset),
            ha='center',
            va='top',
            fontsize=fontsize,
            color=color
        )

        # Maximum value
        ax.annotate(
            f'{maximum[i]:.0f}',
            (x[i], maximum[i]),
            textcoords='offset points',
            xytext=(x_offset, offset),
            ha='center',
            va='bottom',
            fontsize=fontsize,
            color=color
        )


# Calculate mean values and error bars
rx_mean_0, rx_err_0 = calculate_errors(rx_min_0, rx_max_0)
rx_mean_3, rx_err_3 = calculate_errors(rx_min_3, rx_max_3)

eca_mean_0, eca_err_0 = calculate_errors(eca_min_0, eca_max_0)
eca_mean_3, eca_err_3 = calculate_errors(eca_min_3, eca_max_3)


# Create plots
fig, axes = plt.subplots(1, 2, figsize=(14, 6))

# Colors
color_0 = 'tab:blue'
color_3 = 'tab:orange'


# --------------------------------------------------
# RX rate
# --------------------------------------------------

axes[0].errorbar(
    tx_rate, rx_mean_0, yerr=rx_err_0,
    fmt='o-', color=color_0,
    capsize=5, linewidth=2,
    label='DM BC = 0 KHz'
)

axes[0].errorbar(
    tx_rate, rx_mean_3, yerr=rx_err_3,
    fmt='s--', color=color_3,
    capsize=5, linewidth=2,
    label='DM BC = 3,3 KHz'
)

# Display minimum and maximum values
add_min_max_labels(
    axes[0], tx_rate, rx_min_0, rx_max_0, color_0, x_offset=-12
)

add_min_max_labels(
    axes[0], tx_rate, rx_min_3, rx_max_3, color_3, x_offset=12
)

axes[0].set_xlabel('TX rate [us]')
axes[0].set_ylabel('max. RX rate [us]')
axes[0].set_title('max. RX rate vs. TX rate')

# mark measurement points on x-axis
axes[0].set_xticks(tx_rate)
axes[0].tick_params(axis='x', which='major', length=7, width=1.5)

# inverted axis
axes[0].xaxis.set_inverted(True)

# log scale for y-axis
axes[0].set_yscale('log')

axes[0].grid(True, axis='x', linestyle=':', alpha=0.5)
axes[0].legend()


# --------------------------------------------------
# ECA delay
# --------------------------------------------------

axes[1].errorbar(
    tx_rate, eca_mean_0, yerr=eca_err_0,
    fmt='o-', color=color_0,
    capsize=5, linewidth=2,
    label='DM BC = 0 KHz'
)

axes[1].errorbar(
    tx_rate, eca_mean_3, yerr=eca_err_3,
    fmt='s--', color=color_3,
    capsize=5, linewidth=2,
    label='DM BC = 3,3 KHz'
)

# Display minimum and maximum values
add_min_max_labels(
    axes[1], tx_rate, eca_min_0, eca_max_0, color_0, x_offset=-12
)

add_min_max_labels(
    axes[1], tx_rate, eca_min_3, eca_max_3, color_3, x_offset=12
)

axes[1].set_xlabel('TX rate [us]')
axes[1].set_ylabel('max. ECA delay [us]')
axes[1].set_title('max. ECA delay vs. TX rate')

# mark the measurement points on X-axis
axes[1].set_xticks(tx_rate)
axes[1].tick_params(axis='x', which='major', length=7, width=1.5)

# inverted axis
axes[1].xaxis.set_inverted(True)

# log scale for y-axis
axes[1].set_yscale('log')

axes[1].grid(True, axis='x', linestyle=':', alpha=0.5)
axes[1].legend()


# Save and display
plt.tight_layout()

plt.savefig(
    'measurement_rx_rate_4_scu.png',
    dpi=300,
    bbox_inches='tight'
)

plt.show()
